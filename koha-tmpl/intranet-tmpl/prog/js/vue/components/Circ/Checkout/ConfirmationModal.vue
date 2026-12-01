<template>
    <div
        v-if="entry"
        class="modal show d-block"
        :class="isBlocked ? 'audio-alert-warning' : 'audio-alert-action'"
        tabindex="-1"
        role="dialog"
        aria-modal="true"
        @keydown.esc="$emit('dismiss', entry)"
    >
        <div class="modal-dialog modal-lg">
            <div class="modal-content">
                <div class="modal-header">
                    <h1 class="modal-title">
                        {{
                            isBlocked
                                ? $__("Cannot check out")
                                : $__("Please confirm checkout")
                        }}
                    </h1>
                </div>

                <div class="modal-body">
                    <p>
                        {{ $__("Barcode:") }}
                        <strong>{{ entry._barcode }}</strong>
                    </p>

                    <ul class="checkout-messages">
                        <li
                            v-for="message in messages"
                            :key="message.key"
                            :class="message.key"
                        >
                            {{ message.text }}
                            <!-- Escaped by patronHtml -->
                            <span
                                v-if="message.patron"
                                v-html="patronHtml(message.patron)"
                            ></span>
                        </li>
                    </ul>

                    <div
                        v-if="warnings.length"
                        class="alert alert-info checkout-warnings"
                    >
                        <ul>
                            <li
                                v-for="message in warnings"
                                :key="message.key"
                                :class="message.key"
                            >
                                {{ message.text }}
                            </li>
                        </ul>
                    </div>

                    <!-- What to do with the hold or the recall of another
                         patron, as on the legacy page: a pending one is kept
                         unless cancelled, a waiting one is reverted unless
                         cancelled -->
                    <div
                        v-if="holdKey"
                        class="checkout-hold-options"
                        role="group"
                        :aria-label="$__('Hold of another patron')"
                    >
                        <p v-if="holdKey === 'reserved'">
                            <input
                                id="checkout-cancel-hold"
                                type="checkbox"
                                :checked="holdAction === 'cancel'"
                                @change="
                                    holdAction = $event.target.checked
                                        ? 'cancel'
                                        : null
                                "
                            />
                            <label for="checkout-cancel-hold">{{
                                $__("Cancel hold")
                            }}</label>
                        </p>
                        <template v-else>
                            <p>
                                <input
                                    id="checkout-revert-hold"
                                    v-model="holdAction"
                                    type="radio"
                                    value="revert"
                                />
                                <label for="checkout-revert-hold">{{
                                    revertHoldLabel
                                }}</label>
                            </p>
                            <p>
                                <input
                                    id="checkout-cancel-hold"
                                    v-model="holdAction"
                                    type="radio"
                                    value="cancel"
                                />
                                <label for="checkout-cancel-hold">{{
                                    $__("Cancel hold")
                                }}</label>
                            </p>
                        </template>
                    </div>

                    <div
                        v-if="recalled"
                        class="checkout-recall-options"
                        role="group"
                        :aria-label="$__('Recall of another patron')"
                    >
                        <p v-if="!recallWaiting">
                            <input
                                id="checkout-cancel-recall"
                                type="checkbox"
                                :checked="recallAction === 'cancel'"
                                @change="
                                    recallAction = $event.target.checked
                                        ? 'cancel'
                                        : null
                                "
                            />
                            <label for="checkout-cancel-recall">{{
                                $__("Cancel recall")
                            }}</label>
                        </p>
                        <template v-else>
                            <p>
                                <input
                                    id="checkout-revert-recall"
                                    v-model="recallAction"
                                    type="radio"
                                    value="revert"
                                />
                                <label for="checkout-revert-recall">{{
                                    $__("Revert waiting status")
                                }}</label>
                            </p>
                            <p>
                                <input
                                    id="checkout-cancel-recall"
                                    v-model="recallAction"
                                    type="radio"
                                    value="cancel"
                                />
                                <label for="checkout-cancel-recall">{{
                                    $__("Cancel recall")
                                }}</label>
                            </p>
                        </template>
                    </div>

                    <p v-if="invalidDate" class="checkout-due-date">
                        <label for="checkout-confirm-due-date">{{
                            $__("Due date")
                        }}</label>
                        <FlatPickrWrapper
                            id="checkout-confirm-due-date"
                            v-model="dueDate"
                            :config="dueDateConfig"
                            data-flatpickr-enable-time="true"
                        />
                    </p>

                    <p v-if="highHolds" class="circ-override-high-holds">
                        <input
                            id="checkout-keep-loan-length-confirm"
                            v-model="keepLoanLength"
                            type="checkbox"
                        />
                        <label for="checkout-keep-loan-length-confirm">{{
                            $__("Don't decrease loan length based on holds")
                        }}</label>
                    </p>

                    <p v-if="isBlocked && !canOverride && !canCheckoutOnsite">
                        {{ $__("The item cannot be checked out.") }}
                    </p>

                    <p
                        v-if="!isBlocked && !renewIssue"
                        class="checkout-remember"
                    >
                        <input
                            id="checkout-remember-confirmations"
                            v-model="remember"
                            type="checkbox"
                        />
                        <label for="checkout-remember-confirmations">{{
                            $__("Remember for the session for this patron")
                        }}</label>
                    </p>
                </div>

                <div class="modal-footer">
                    <template v-if="isBlocked">
                        <button
                            v-if="canCheckoutOnsite"
                            type="button"
                            class="btn btn-default approve checkout-onsite"
                            :disabled="processing"
                            @click="$emit('onsite', entry)"
                        >
                            <i class="fa fa-check"></i>
                            {{ $__("Check out on-site") }}
                        </button>
                        <button
                            v-if="canOverride"
                            ref="primaryButton"
                            type="button"
                            class="btn btn-default approve"
                            :disabled="processing"
                            @click="$emit('override', entry, choices())"
                        >
                            <i class="fa fa-check"></i>
                            {{ $__("Override blocking and check out") }}
                        </button>
                        <button
                            ref="dismissButton"
                            type="button"
                            class="btn btn-default deny"
                            :disabled="processing"
                            @click="$emit('dismiss', entry)"
                        >
                            <i class="fa fa-times"></i>
                            {{
                                canOverride || canCheckoutOnsite
                                    ? $__("Don't check out")
                                    : $__("Continue")
                            }}
                        </button>
                    </template>
                    <template v-else>
                        <button
                            ref="primaryButton"
                            type="button"
                            class="btn btn-default approve"
                            :disabled="processing"
                            @click="$emit('confirm', entry, choices())"
                        >
                            <i class="fa fa-check"></i>
                            {{
                                renewIssue
                                    ? $__("Yes, renew (Y)")
                                    : $__("Yes, check out (Y)")
                            }}
                        </button>
                        <button
                            ref="dismissButton"
                            type="button"
                            class="btn btn-default deny"
                            :disabled="processing"
                            @click="$emit('dismiss', entry)"
                        >
                            <i class="fa fa-times"></i>
                            {{
                                renewIssue
                                    ? $__("No, don't renew (N)")
                                    : $__("No, don't check out (N)")
                            }}
                        </button>
                    </template>
                </div>
            </div>
        </div>
    </div>
    <div v-if="entry" class="modal-backdrop show"></div>
</template>

<script>
import { computed, nextTick, onBeforeUnmount, ref, watch } from "vue";
import { $__ } from "@koha-vue/i18n";
import { checkoutMessages } from "./checkout-messages.js";
import FlatPickrWrapper from "../../FlatPickrWrapper.vue";

export default {
    components: { FlatPickrWrapper },
    props: {
        entry: {
            type: Object,
            default: null,
        },
        canOverride: {
            type: Boolean,
            default: false,
        },
        processing: {
            type: Boolean,
            default: false,
        },
        libraryName: {
            type: Function,
            default: id => id,
        },
        patron: {
            type: Function,
            default: () => null,
        },
        // A blocked checkout can be an on-site checkout instead
        canCheckoutOnsite: {
            type: Boolean,
            default: false,
        },
    },
    emits: ["confirm", "override", "onsite", "dismiss"],
    setup(props, { emit }) {
        const primaryButton = ref(null);
        const dismissButton = ref(null);

        const isBlocked = computed(() => props.entry?._status === "blocked");

        const context = computed(() => ({
            libraryName: props.libraryName,
            patron: props.patron,
        }));

        const messages = computed(() =>
            checkoutMessages(
                isBlocked.value ? props.entry._blockers : props.entry._confirms,
                context.value
            )
        );

        const warnings = computed(() =>
            isBlocked.value
                ? []
                : checkoutMessages(props.entry._warnings, context.value)
        );

        // The keys the user answers: the confirmations, or the blockers
        // when they can be overridden
        const answered = computed(() => {
            if (!props.entry) return {};
            if (isBlocked.value)
                return props.canOverride ? props.entry._blockers || {} : {};
            return props.entry._confirms || {};
        });

        const HOLD_KEYS = [
            "reserved",
            "reserve_waiting",
            "transferred",
            "processing",
        ];
        const holdKey = computed(
            () => HOLD_KEYS.find(key => key in answered.value) || null
        );
        const revertHoldLabel = computed(
            () =>
                ({
                    transferred: $__("Revert hold transfer status"),
                    processing: $__("Revert In Processing status"),
                })[holdKey.value] || $__("Revert waiting status")
        );

        // The recall is embedded in the payload (x-koha-embed: recall)
        const recalled = computed(() => answered.value.recalled || null);
        const recallWaiting = computed(
            () => recalled.value?.recall?.status === "waiting"
        );

        const highHolds = computed(
            () => !isBlocked.value && "high_holds" in answered.value
        );

        // The item is checked out to this patron: confirming renews it
        const renewIssue = computed(
            () => !isBlocked.value && "renew_issue" in answered.value
        );

        // The requested due date is in the past: it can be changed here
        const invalidDate = computed(
            () => !isBlocked.value && "invalid_date" in answered.value
        );
        const dueDateConfig = {
            enableTime: true,
            dateFormat: "Y-m-d\\TH:i:S",
            altFormat:
                (window.flatpickr_dateformat_string || "Y-m-d") +
                ", " +
                (window.flatpickr_timeformat_string || "H:i"),
        };

        const holdAction = ref(null);
        const recallAction = ref(null);
        const keepLoanLength = ref(false);
        const remember = ref(false);
        const dueDate = ref("");

        // Legacy defaults: waiting ones are reverted, pending ones are kept
        watch(
            [() => props.entry, holdKey, recallWaiting],
            () => {
                holdAction.value =
                    holdKey.value && holdKey.value !== "reserved"
                        ? "revert"
                        : null;
                recallAction.value = recallWaiting.value ? "revert" : null;
                keepLoanLength.value = false;
                remember.value = false;
                dueDate.value = props.entry?._settings?.due_date || "";
            },
            { immediate: true }
        );

        function choices() {
            return {
                hold_action: holdAction.value,
                recall_action: recallAction.value,
                keep_loan_length: keepLoanLength.value,
                remember: remember.value,
                due_date:
                    invalidDate.value &&
                    dueDate.value !== props.entry?._settings?.due_date
                        ? dueDate.value
                        : null,
            };
        }

        // The other patron, as HTML. $patron_to_html escapes its output and
        // shows 'A patron from <library>' when the patron is redacted. If the
        // patron could not be fetched, only its id is known.
        function patronHtml({ patron, patron_id }) {
            if (patron) {
                return $patron_to_html(patron, {
                    url: true,
                    display_cardnumber: true,
                });
            }
            const id = encodeURIComponent(patron_id);
            const text = $__("Patron #%s")
                .replace("%s", String(patron_id))
                .replace(/[&<>"']/g, c => `&#${c.charCodeAt(0)};`);
            return `<a href="/cgi-bin/koha/members/moremember.pl?borrowernumber=${id}">${text}</a>`;
        }

        // Y and N answer the confirmation, as on the legacy page
        function onKeydown(event) {
            if (!props.entry || props.processing || isBlocked.value) return;
            const key = event.key?.toLowerCase();
            if (key === "y") {
                event.preventDefault();
                emit("confirm", props.entry, choices());
            } else if (key === "n") {
                event.preventDefault();
                emit("dismiss", props.entry);
            }
        }

        watch(
            () => props.entry,
            entry => {
                if (entry) {
                    document.addEventListener("keydown", onKeydown);
                    nextTick(() =>
                        (primaryButton.value || dismissButton.value)?.focus()
                    );
                } else {
                    document.removeEventListener("keydown", onKeydown);
                }
            },
            { immediate: true }
        );

        onBeforeUnmount(() =>
            document.removeEventListener("keydown", onKeydown)
        );

        return {
            primaryButton,
            dismissButton,
            isBlocked,
            messages,
            warnings,
            patronHtml,
            holdKey,
            revertHoldLabel,
            recalled,
            recallWaiting,
            highHolds,
            holdAction,
            recallAction,
            keepLoanLength,
            remember,
            renewIssue,
            invalidDate,
            dueDate,
            dueDateConfig,
            choices,
        };
    },
};
</script>
