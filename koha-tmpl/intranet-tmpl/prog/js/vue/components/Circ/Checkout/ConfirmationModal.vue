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

                    <p v-if="isBlocked && !canOverride">
                        {{ $__("The item cannot be checked out.") }}
                    </p>
                </div>

                <div class="modal-footer">
                    <template v-if="isBlocked">
                        <button
                            v-if="canOverride"
                            ref="primaryButton"
                            type="button"
                            class="btn btn-default approve"
                            :disabled="processing"
                            @click="$emit('override', entry)"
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
                                canOverride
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
                            @click="$emit('confirm', entry)"
                        >
                            <i class="fa fa-check"></i>
                            {{ $__("Yes, check out (Y)") }}
                        </button>
                        <button
                            ref="dismissButton"
                            type="button"
                            class="btn btn-default deny"
                            :disabled="processing"
                            @click="$emit('dismiss', entry)"
                        >
                            <i class="fa fa-times"></i>
                            {{ $__("No, don't check out (N)") }}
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

export default {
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
    },
    emits: ["confirm", "override", "dismiss"],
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
                emit("confirm", props.entry);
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
        };
    },
};
</script>
