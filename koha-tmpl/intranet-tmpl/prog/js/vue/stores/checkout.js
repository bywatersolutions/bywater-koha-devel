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
            const response = await APIClient.checkout.checkouts.create(body, {
                confirmation,
                overrides: entry._overrides,
            });
            const data = await response.json();

            if (response.status === 201) {
                // The checkout does not list the overridden blockers: they
                // are the ones sent, as the request would fail otherwise
                Object.assign(entry, {
                    checkout: data,
                    _status: "checked_out",
                    _forced: [
                        ...new Set([...entry._forced, ...entry._overrides]),
                    ],
                    _confirmation_token: null,
                });
                return { status: "checked_out", data };
            }

            if (response.status === 412) {
                Object.assign(entry, {
                    _status: "pending_confirmation",
                    _confirms: data.confirms || {},
                    _warnings: data.warnings || {},
                    _forced: data.forced || [],
                    _confirmation_token: data.confirmation_token,
                });
                return { status: "pending_confirmation", data };
            }

            if (
                response.status === 403 &&
                data.error_code === "checkout_blocked"
            ) {
                Object.assign(entry, {
                    _status: "blocked",
                    _blockers: data.blockers || {},
                    _confirmation_token: null,
                });
                return { status: "blocked", data };
            }

            if (response.status === 403 && data.policy) {
                // Refused because of the policy: refresh it so the UI stops
                // offering what is no longer allowed
                applyPolicy(data.policy);
            }

            const message =
                response.status === 404
                    ? $__("No item with barcode: %s").replace(
                          "%s",
                          entry._barcode
                      )
                    : _errorMessages[data.error_code] ||
                      data.error ||
                      $__("An error occurred");
            Object.assign(entry, { _status: "error", _error: message });
            lastError.value = message;
            return { status: "error", data };
        } catch (error) {
            const message = $__("Network error. Please try again.");
            Object.assign(entry, { _status: "error", _error: message });
            lastError.value = message;
            return { status: "error", data: null };
        } finally {
            processing.value = false;
        }
    }

    const _errorMessages = {
        library_not_allowed: $__(
            "Checkouts are restricted to the logged in library."
        ),
        ITEM_ID_NOT_MATCHING_EXTERNAL_ID: $__(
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
        canOverride,
        checkout,
        confirm,
        override,
        dismiss,
    };
});
