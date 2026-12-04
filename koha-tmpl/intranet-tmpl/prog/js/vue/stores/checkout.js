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

    // Checkout settings, as on the legacy page. The due date is kept only if
    // remembered, on-site only with OnSiteCheckoutAutoCheck; the others stay
    // as set for the next checkouts
    const settings = reactive({
        due_date: "",
        remember_due_date: false,
        auto_renew: false,
        keep_loan_length: false,
        onsite_checkout: false,
    });

    // Checkout session token: returned by each checkout, passed on the next
    // one. Within a session, debt checks are not repeated (see POST
    // /checkouts)
    const sessionToken = ref(null);

    // The patron the page checks out to (e.g. whether they opted out of
    // automatic renewal)
    const currentPatron = ref(null);
    if (patronId) {
        APIClient.patron.patrons
            .get(patronId)
            .then(p => {
                currentPatron.value = p;
            })
            .catch(() => {});
    }

    const canAutoRenew = computed(
        () =>
            !!policy.set_automatic_renewal &&
            currentPatron.value?.autorenew_checkouts !== false
    );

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
            // The settings the item is checked out with. They are kept for
            // the confirming request, as the confirmation token is bound to
            // them
            _settings: {
                due_date: policy.specify_due_date ? settings.due_date : "",
                onsite_checkout:
                    !!policy.onsite_checkouts && settings.onsite_checkout,
                auto_renew: canAutoRenew.value && settings.auto_renew,
                keep_loan_length:
                    !!policy.decrease_loan_high_holds &&
                    settings.keep_loan_length,
            },
            // What to do with the hold or recall of another patron
            _hold_action: null,
            _recall_action: null,
            // Remember the confirmations for the next checkouts of the patron
            _remember: false,
        };
        checkouts.value.unshift(entry);
        return _attempt(checkouts.value[0]);
    }

    /**
     * Confirm the confirmations of a pending entry (412 flow): the request
     * is repeated with the confirmation token, and the choices made in the
     * confirmation dialog (what to do with the hold or recall of another
     * patron, keeping the loan length of an item in high demand).
     */
    function confirm(entry, choices = {}) {
        _applyChoices(entry, choices);
        return _attempt(entry, { confirmation: entry._confirmation_token });
    }

    /**
     * Override the blockers of a blocked entry (403 flow): the request is
     * repeated overriding them. Confirmations may still be required.
     */
    function override(entry, choices = {}) {
        _applyChoices(entry, choices);
        entry._overrides = Object.keys(entry._blockers);
        return _attempt(entry);
    }

    function _applyChoices(entry, choices) {
        entry._hold_action = choices.hold_action || null;
        entry._recall_action = choices.recall_action || null;
        entry._remember = !!choices.remember;
        if (choices.keep_loan_length) entry._settings.keep_loan_length = true;
        // A new due date, when the requested one is not valid
        if (choices.due_date) entry._settings.due_date = choices.due_date;
    }

    /**
     * Check a blocked item out on-site instead (OnSiteCheckoutsForce): the
     * blockers of on-site checkouts are relaxed.
     */
    function checkoutOnsite(entry) {
        entry._settings.onsite_checkout = true;
        entry._overrides = [];
        entry._blockers = {};
        return _attempt(entry);
    }

    // Fast cataloging (unknown barcode): the page is left to add the record
    // and the item, and checks the item out when back. What the page holds
    // in memory is handed over through the tab's sessionStorage, as the
    // legacy page keeps the sticky due date in the session
    const FAST_CATALOGING_KEY = "koha.checkout.fast_cataloging";

    function fastCatalogingUrl(entry) {
        const params = new URLSearchParams({
            frameworkcode: "FA",
            barcode: entry._barcode,
            circborrowernumber: patronId,
        });
        if (libraryId) params.set("branch", libraryId);
        return "/cgi-bin/koha/cataloguing/addbiblio.pl?" + params.toString();
    }

    /**
     * Leave the page to add the record and the item of an unknown barcode.
     * The checkout settings and session are kept for the way back.
     */
    function startFastCataloging(entry) {
        try {
            sessionStorage.setItem(
                FAST_CATALOGING_KEY,
                JSON.stringify({
                    patron_id: patronId,
                    barcode: entry._barcode,
                    settings: { ...settings },
                    session: sessionToken.value,
                    // Set by the page the cataloging returns to (see
                    // circulation.tt): an abandoned attempt is not resumed
                    ready: false,
                })
            );
        } catch (e) {
            // No storage: the item is not checked out automatically when back
        }
        window.location.href = fastCatalogingUrl(entry);
    }

    /**
     * Back from fast cataloging: restores the settings and the session and
     * returns the barcode to check out, if the item was just added for this
     * patron. The hand-over is consumed whatever its state.
     */
    function resumeFastCataloging() {
        let handover = null;
        try {
            handover = JSON.parse(sessionStorage.getItem(FAST_CATALOGING_KEY));
            sessionStorage.removeItem(FAST_CATALOGING_KEY);
        } catch (e) {
            return null;
        }
        if (!handover?.ready || handover.patron_id !== patronId) return null;

        Object.assign(settings, handover.settings || {});
        if (handover.session) sessionToken.value = handover.session;
        return handover.barcode || null;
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
        const s = entry._settings;
        if (s.due_date) body.due_date = s.due_date;
        if (s.onsite_checkout) body.onsite_checkout = true;
        if (s.auto_renew) body.auto_renew = true;

        // Keeping the loan length of an item in high demand is an override
        const overrides = [
            ...entry._overrides,
            ...(s.keep_loan_length ? ["high_holds"] : []),
        ];

        try {
            const { checkout: data, session } =
                await APIClient.checkout.checkouts.create(body, {
                    confirmation,
                    overrides,
                    hold_action: entry._hold_action,
                    recall_action: entry._recall_action,
                    remember_confirmations: entry._remember,
                    session: sessionToken.value,
                });
            if (session) sessionToken.value = session;
            _afterCheckout();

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

        // Unknown barcode: the record can be added with fast cataloging
        if (error.status === 404) entry._unknown_barcode = true;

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

    // The settings that are not kept for the next checkout are reset, as on
    // the legacy page
    function _afterCheckout() {
        if (!settings.remember_due_date) settings.due_date = "";
        if (!policy.onsite_checkout_auto_check)
            settings.onsite_checkout = false;
    }

    const _errorMessages = {
        library_not_allowed: $__(
            "Checkouts are restricted to the logged in library."
        ),
        due_date_not_allowed: $__("Specifying a due date is not allowed."),
        onsite_checkouts_disabled: $__("On-site checkouts are disabled."),
        auto_renew_not_allowed: $__(
            "Setting automatic renewal is not allowed."
        ),
        patron_opted_out_of_auto_renewal: $__(
            "The patron opted out of automatic renewal."
        ),
        hold_handling_required: $__(
            "The item is on hold for another patron: choose what to do with the hold."
        ),
        recall_handling_required: $__(
            "The item is recalled by another patron: choose what to do with the recall."
        ),
        revert_hold_requires_waiting_hold: $__(
            "Only a waiting hold can be reverted."
        ),
        revert_recall_requires_waiting_recall: $__(
            "Only a waiting recall can be reverted."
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
        settings,
        canAutoRenew,
        currentPatron,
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
        checkoutOnsite,
        dismiss,
        fastCatalogingUrl,
        startFastCataloging,
        resumeFastCataloging,
    };
});
