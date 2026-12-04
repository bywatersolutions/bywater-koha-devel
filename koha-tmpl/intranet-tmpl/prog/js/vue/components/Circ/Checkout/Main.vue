<template>
    <div id="checkout-app">
        <h1>{{ $__("Check out") }}</h1>

        <div
            v-if="lastError"
            class="alert alert-danger audio-alert-warning"
            role="alert"
        >
            {{ lastError }}
        </div>

        <BarcodeInput
            ref="barcodeInputRef"
            :disabled="isInputBlocked"
            @submit="onBarcodeScan"
        />

        <CheckoutSettings :disabled="isInputBlocked" />

        <ConfirmationModal
            :entry="pendingEntry"
            :can-override="store.canOverride(pendingEntry)"
            :processing="processing"
            :library-name="store.libraryName"
            :patron="store.patron"
            :can-checkout-onsite="canCheckoutOnsite"
            @confirm="onConfirm"
            @override="onOverride"
            @onsite="onOnsite"
            @dismiss="onDismiss"
        />

        <CheckedOutItems
            :checkouts="checkouts"
            :library-name="store.libraryName"
            :audio-alerts="!!policy.global?.audio_alerts"
            :fast-cataloging-url="
                policy.fast_cataloging ? store.fastCatalogingUrl : null
            "
            @fast-cataloging="store.startFastCataloging"
        />
    </div>
</template>

<script>
import { computed, nextTick, onMounted, ref, watch } from "vue";
import { storeToRefs } from "pinia";
import { useCheckoutStore } from "../../../stores/checkout.js";
import BarcodeInput from "./BarcodeInput.vue";
import CheckedOutItems from "./CheckedOutItems.vue";
import CheckoutSettings from "./CheckoutSettings.vue";
import ConfirmationModal from "./ConfirmationModal.vue";

export default {
    components: {
        BarcodeInput,
        CheckedOutItems,
        CheckoutSettings,
        ConfirmationModal,
    },
    setup() {
        const store = useCheckoutStore();
        const { checkouts, processing, lastError, pendingEntry, policy } =
            storeToRefs(store);
        const barcodeInputRef = ref(null);

        // Checkouts are attempted one at a time: the user answers the
        // pending one before scanning the next barcode
        const isInputBlocked = computed(
            () => processing.value || !!pendingEntry.value
        );

        // With OnSiteCheckoutsForce, a blocked checkout can still be an
        // on-site checkout, as on the legacy page
        const canCheckoutOnsite = computed(
            () =>
                !!policy.value.onsite_checkouts &&
                !!policy.value.onsite_checkouts_force &&
                pendingEntry.value?._status === "blocked" &&
                !pendingEntry.value?._settings?.onsite_checkout
        );

        watch(isInputBlocked, blocked => {
            if (!blocked) nextTick(() => barcodeInputRef.value?.focus());
        });

        // AudioAlerts: the page is not reloaded after each checkout, so the
        // check js_includes.inc runs on page load is repeated once the
        // outcome has been rendered. Plays the sound of the first configured
        // selector that matches, as the check-in page does.
        function playAudioAlert() {
            if (!policy.value.global?.audio_alerts) return;
            const alerts = window.AUDIO_ALERTS;
            if (!alerts || typeof window.playSound !== "function") return;
            nextTick(() => {
                for (const alert of Object.values(alerts)) {
                    let found = false;
                    try {
                        found = window.$
                            ? window.$(alert.selector).length > 0
                            : !!document.querySelector(alert.selector);
                    } catch (e) {
                        // Invalid selector configured, skip it
                    }
                    if (found) {
                        window.playSound(alert.sound);
                        break;
                    }
                }
            });
        }

        async function onBarcodeScan(barcode) {
            await store.checkout(barcode);
            playAudioAlert();
        }

        async function onConfirm(entry, choices) {
            await store.confirm(entry, choices);
            playAudioAlert();
        }

        async function onOverride(entry, choices) {
            await store.override(entry, choices);
            playAudioAlert();
        }

        async function onOnsite(entry) {
            await store.checkoutOnsite(entry);
            playAudioAlert();
        }

        function onDismiss(entry) {
            store.dismiss(entry);
        }

        // Back from fast cataloging: check the added item out
        onMounted(() => {
            const barcode = store.resumeFastCataloging();
            if (barcode) onBarcodeScan(barcode);
        });

        return {
            store,
            checkouts,
            processing,
            lastError,
            pendingEntry,
            policy,
            barcodeInputRef,
            isInputBlocked,
            canCheckoutOnsite,
            onBarcodeScan,
            onConfirm,
            onOverride,
            onOnsite,
            onDismiss,
        };
    },
};
</script>
