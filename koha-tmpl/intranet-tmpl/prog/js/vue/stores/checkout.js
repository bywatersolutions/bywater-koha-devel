import { defineStore } from "pinia";
import { computed, reactive, ref } from "vue";
import { APIClient } from "../fetch/api-client.js";
import { $__ } from "@koha-vue/i18n";

export const useCheckoutStore = defineStore("checkout", () => {
    // Flat view of the module policy: the checkout keys plus `global`
    const policy = reactive({});
    applyPolicy(window.__MODULE_POLICY__);
    const libraryId = window.__LIBRARY_ID__ || null;
    const patronId = window.__PATRON_ID__ || null;
    const libraries = ref({});
    const checkouts = ref([]);
    const processing = ref(false);
    const lastError = ref(null);

    // Fetch libraries for name resolution
    APIClient.library.libraries
        .getAll()
        .then(libs => {
            const map = {};
            for (const lib of libs || []) {
                map[lib.library_id] = lib.name;
            }
            libraries.value = map;
        })
        .catch(() => {});

    function libraryName(library_id) {
        return libraries.value[library_id] || library_id || "";
    }

    // Other patrons referred to by the blockers and confirmations (the
    // patron an item is checked out to, the patron a hold is for). Payloads
    // carry their patron_id only: they are fetched from the API, which
    // redacts what the user is not allowed to see. null when not found.
    const patrons = ref({});

    function patron(patron_id) {
        if (patron_id === undefined || patron_id === null) return null;
        return patrons.value[String(patron_id)] ?? null;
    }

    async function _loadPatrons(...groups) {
        const ids = new Set();
        for (const group of groups) {
            for (const payload of Object.values(group || {})) {
                if (
                    payload?.patron_id !== undefined &&
                    payload.patron_id !== null
                ) {
                    ids.add(String(payload.patron_id));
                }
            }
        }
        await Promise.all(
            [...ids]
                .filter(id => !(id in patrons.value))
                .map(id =>
                    APIClient.patron.patrons
                        .get(id, { "x-koha-embed": "library" })
                        .then(p => {
                            patrons.value[id] = p;
                        })
                        .catch(() => {
                            patrons.value[id] = null;
                        })
                )
        );
    }

    /**
     * The checkout waiting for the user: confirmations to confirm or
     * blockers to override. Checkouts are attempted one at a time.
     */
    const pendingEntry = computed(
        () =>
            checkouts.value.find(
                c =>
                    c._status === "pending_confirmation" ||
                    c._status === "blocked"
            ) || null
    );

    /**
     * Whether the blockers of the entry can all be overridden by the user.
     */
    function canOverride(entry) {
        if (!policy.force_checkout) return false;
        const unforceable = policy.unforceable_blockers || [];
        const keys = Object.keys(entry?._blockers || {});
        return keys.length > 0 && keys.every(key => !unforceable.includes(key));
    }

    /**
     * Check an item out to the patron. The entry is added to the list
     * whatever the outcome.
     */
    async function checkout(barcode) {
        const entry = {
            checkout: null,
            _barcode: barcode,
            _status: "processing",
            _confirms: {},
            _warnings: {},
            _blockers: {},
            _forced: [],
            _overrides: [],
            _confirmation_token: null,
        };
        checkouts.value.unshift(entry);
        return _attempt(checkouts.value[0]);
    }

    /**
     * Confirm the confirmations of a pending entry (412 flow): the request
     * is repeated with the confirmation token.
     */
    function confirm(entry) {
        return _attempt(entry, { confirmation: entry._confirmation_token });
    }

    /**
     * Override the blockers of a blocked entry (403 flow): the request is
     * repeated overriding them. Confirmations may still be required.
     */
    function override(entry) {
        entry._overrides = Object.keys(entry._blockers);
        return _attempt(entry);
    }

    /**
     * The user decided not to check the item out.
     */
    function dismiss(entry) {
        Object.assign(entry, {
            _status: "dismissed",
            _confirmation_token: null,
        });
    }

    async function _attempt(entry, { confirmation } = {}) {
        processing.value = true;
        lastError.value = null;

        const body = { external_id: entry._barcode, patron_id: patronId };
        if (libraryId) body.library_id = libraryId;

        try {
            const data = await APIClient.checkout.checkouts.create(body, {
                confirmation,
                overrides: entry._overrides,
            });

            // The checkout does not list the overridden blockers: they are
            // the ones sent, as the request would fail otherwise
            Object.assign(entry, {
                checkout: data,
                _status: "checked_out",
                _forced: [...new Set([...entry._forced, ...entry._overrides])],
                _confirmation_token: null,
            });
            return { status: "checked_out", data };
        } catch (error) {
            return _checkoutError(entry, error);
        } finally {
            processing.value = false;
        }
    }

    /**
     * Handle a checkout refused by the API (the HTTP client throws for
     * non-2xx responses, with the status and the response body):
     * confirmations and blockers are shown in the modal, other errors are
     * reported on the entry.
     */
    async function _checkoutError(entry, error) {
        if (error?.status === undefined) {
            const message = $__("Network error. Please try again.");
            Object.assign(entry, { _status: "error", _error: message });
            lastError.value = message;
            return { status: "error", data: null };
        }

        const data = error.body || {};

        if (error.status === 412) {
            await _loadPatrons(data.confirms, data.warnings);
            Object.assign(entry, {
                _status: "pending_confirmation",
                _confirms: data.confirms || {},
                _warnings: data.warnings || {},
                _forced: data.forced || [],
                _confirmation_token: data.confirmation_token,
            });
            return { status: "pending_confirmation", data };
        }

        if (error.status === 403 && data.error_code === "checkout_blocked") {
            await _loadPatrons(data.blockers);
            Object.assign(entry, {
                _status: "blocked",
                _blockers: data.blockers || {},
                _confirmation_token: null,
            });
            return { status: "blocked", data };
        }

        if (error.status === 403 && data.policy) {
            // Refused because of the policy: refresh it so the UI stops
            // offering what is no longer allowed
            applyPolicy(data.policy);
        }

        const message =
            error.status === 404
                ? $__("No item with barcode: %s").replace("%s", entry._barcode)
                : _errorMessages[data.error_code] ||
                  data.error ||
                  $__("An error occurred");
        Object.assign(entry, { _status: "error", _error: message });
        lastError.value = message;
        return { status: "error", data };
    }

    const _errorMessages = {
        library_not_allowed: $__(
            "Checkouts are restricted to the logged in library."
        ),
        item_id_not_matching_external_id: $__(
            "The item id and the barcode belong to different items."
        ),
    };

    function applyPolicy(envelope) {
        if (!envelope || envelope.module !== "checkout") return;
        Object.assign(policy, envelope.checkout || {}, {
            global: envelope.global || {},
        });
    }

    return {
        policy,
        patronId,
        libraries,
        checkouts,
        processing,
        lastError,
        pendingEntry,
        libraryName,
        patron,
        canOverride,
        checkout,
        confirm,
        override,
        dismiss,
    };
});
