<template>
    <form @submit.prevent="onSubmit" class="checkout-form">
        <fieldset id="circ_circulation_issue">
            <label class="circ_barcode" for="checkout-barcode">{{
                $__("Enter item barcode:")
            }}</label>
            <div class="form-control-group">
                <input
                    id="checkout-barcode"
                    ref="barcodeInput"
                    v-model="barcode"
                    type="text"
                    size="14"
                    class="barcode focus"
                    :disabled="disabled"
                    autocomplete="off"
                />
                <button
                    type="submit"
                    class="btn btn-primary"
                    :disabled="disabled || !barcode.trim()"
                >
                    {{ $__("Check out") }}
                </button>
            </div>
        </fieldset>
    </form>
</template>

<script>
import { ref, nextTick, onMounted } from "vue";

export default {
    props: {
        disabled: {
            type: Boolean,
            default: false,
        },
    },
    emits: ["submit"],
    setup(props, { emit }) {
        const barcode = ref("");
        const barcodeInput = ref(null);

        function onSubmit() {
            const value = barcode.value.trim();
            if (!value) return;
            emit("submit", value);
            barcode.value = "";
        }

        function focus() {
            nextTick(() => {
                if (barcodeInput.value) {
                    barcodeInput.value.focus();
                }
            });
        }

        onMounted(() => {
            // Delay initial focus to run after staff-global.js, which
            // focuses the header search on $(document).ready()
            setTimeout(() => focus(), 500);
        });

        return {
            barcode,
            barcodeInput,
            onSubmit,
            focus,
        };
    },
};
</script>
