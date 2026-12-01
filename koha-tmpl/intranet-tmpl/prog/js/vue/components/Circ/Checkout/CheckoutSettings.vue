<template>
    <div class="circ-settings checkout-settings" style="display: block">
        <div
            v-if="policy.specify_due_date"
            id="specify-due-date"
            class="circ-setting date-select"
        >
            <label for="checkout-due-date" class="hint d-block">
                {{
                    dateFormatHint
                        ? $__("Specify due date (%s):").replace(
                              "%s",
                              dateFormatHint
                          )
                        : $__("Specify due date:")
                }}
            </label>
            <!-- The data attributes are read by the Koha flatpickr defaults
                 (calendar.inc): date and time input mask -->
            <FlatPickrWrapper
                id="checkout-due-date"
                v-model="settings.due_date"
                :config="dueDateConfig"
                :disabled="disabled"
                data-flatpickr-enable-time="true"
                data-flatpickr-futuredate="true"
            />
            <div class="circ-setting">
                <input
                    id="checkout-remember-due-date"
                    v-model="settings.remember_due_date"
                    type="checkbox"
                    :disabled="disabled"
                />
                <label for="checkout-remember-due-date">{{
                    $__("Remember for session")
                }}</label>
            </div>
        </div>

        <div
            v-if="policy.set_automatic_renewal"
            id="set-automatic-renewal"
            class="circ-setting"
        >
            <input
                id="checkout-auto-renew"
                v-model="settings.auto_renew"
                type="checkbox"
                :disabled="disabled || !canAutoRenew"
                :title="
                    canAutoRenew
                        ? ''
                        : $__('Patron has opted out of auto-renewal')
                "
            />
            <label for="checkout-auto-renew">{{
                $__("Automatic renewal")
            }}</label>
        </div>

        <div
            v-if="policy.decrease_loan_high_holds"
            id="set-high-holds-override"
            class="circ-setting"
        >
            <input
                id="checkout-keep-loan-length"
                v-model="settings.keep_loan_length"
                type="checkbox"
                :disabled="disabled"
            />
            <label for="checkout-keep-loan-length">{{
                $__("Don't decrease checkout length based on holds")
            }}</label>
        </div>

        <div
            v-if="policy.onsite_checkouts"
            id="onsite-checkout-select"
            class="circ-setting"
        >
            <input
                id="checkout-onsite"
                v-model="settings.onsite_checkout"
                type="checkbox"
                :disabled="disabled"
            />
            <label for="checkout-onsite">{{ $__("On-site checkout") }}</label>
        </div>
    </div>
</template>

<script>
import { watch } from "vue";
import { storeToRefs } from "pinia";
import { useCheckoutStore } from "../../../stores/checkout.js";
import FlatPickrWrapper from "../../FlatPickrWrapper.vue";

export default {
    components: { FlatPickrWrapper },
    props: {
        // A checkout is being processed or waits for an answer: the
        // settings it was sent with can't change
        disabled: {
            type: Boolean,
            default: false,
        },
    },
    setup() {
        const store = useCheckoutStore();
        const { policy, settings, canAutoRenew } = storeToRefs(store);

        // A due date and time, without offset: the API reads it in the Koha
        // time zone
        const dueDateConfig = {
            enableTime: true,
            dateFormat: "Y-m-d\\TH:i:S",
            altFormat:
                (window.flatpickr_dateformat_string || "Y-m-d") +
                ", " +
                (window.flatpickr_timeformat_string || "H:i"),
        };

        // Configured date format (dateformat syspref), as set by
        // calendar.inc for flatpickr. E.g. "d/m/Y" -> "DD/MM/YYYY"
        const dateFormatHint = (window.flatpickr_dateformat_string || "")
            .replace("d", "DD")
            .replace("m", "MM")
            .replace("Y", "YYYY");

        // The patron opted out of automatic renewal
        watch(canAutoRenew, allowed => {
            if (!allowed) settings.value.auto_renew = false;
        });

        return {
            policy,
            settings,
            canAutoRenew,
            dueDateConfig,
            dateFormatHint,
        };
    },
};
</script>
