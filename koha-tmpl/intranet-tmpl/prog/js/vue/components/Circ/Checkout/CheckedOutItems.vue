<template>
    <div v-if="checkouts.length" id="checkouts-session">
        <h2>{{ $__("Checked out in this session") }}</h2>
        <table class="table table-striped" id="checkouts-session-table">
            <thead>
                <tr>
                    <th>{{ $__("Due date") }}</th>
                    <th>{{ $__("Title") }}</th>
                    <th>{{ $__("Barcode") }}</th>
                    <th>{{ $__("Status / Messages") }}</th>
                </tr>
            </thead>
            <tbody>
                <tr
                    v-for="(entry, index) in checkouts"
                    :key="index"
                    :class="rowClass(entry)"
                >
                    <td>{{ formatDateTime(entry.checkout?.due_date) }}</td>
                    <td>
                        <template v-if="biblio(entry)">
                            <a
                                :href="`/cgi-bin/koha/catalogue/detail.pl?biblionumber=${biblio(entry).biblio_id}`"
                                >{{ biblio(entry).title }}</a
                            >
                            <span v-if="biblio(entry).author">
                                {{ $__("by") }} {{ biblio(entry).author }}</span
                            >
                        </template>
                    </td>
                    <td>
                        <a
                            v-if="entry.checkout?.item"
                            :href="`/cgi-bin/koha/catalogue/moredetail.pl?biblionumber=${entry.checkout.item.biblio_id}&itemnumber=${entry.checkout.item.item_id}`"
                            >{{ entry.checkout.item.external_id }}</a
                        >
                        <span v-else>{{ entry._barcode }}</span>
                    </td>
                    <td>
                        <span
                            v-if="entry._status === 'checked_out'"
                            :class="{
                                'audio-alert-success':
                                    audioAlerts && index === 0,
                            }"
                        >
                            {{ $__("Checked out") }}
                        </span>
                        <span v-else-if="entry._status === 'dismissed'">
                            {{ $__("Not checked out") }}
                        </span>
                        <span v-else-if="entry._status === 'error'">
                            {{ $__("Not checked out:") }} {{ entry._error }}
                            <a
                                v-if="
                                    entry._unknown_barcode && fastCatalogingUrl
                                "
                                class="btn btn-default btn-xs fast-cataloging"
                                :href="fastCatalogingUrl(entry)"
                                @click.prevent="$emit('fast-cataloging', entry)"
                                ><i class="fa fa-plus"></i>
                                {{ $__("Add record using fast cataloging") }}</a
                            >
                        </span>
                        <span v-else-if="entry._status === 'blocked'">
                            {{ $__("Blocked") }}
                        </span>
                        <span
                            v-else-if="entry._status === 'pending_confirmation'"
                        >
                            {{ $__("Waiting for confirmation") }}
                        </span>
                        <span v-else>{{ $__("Processing...") }}</span>
                        <div
                            v-if="
                                entry._status === 'checked_out' &&
                                entry._forced.length
                            "
                            class="checkout-forced"
                        >
                            <i class="fa fa-exclamation-triangle"></i>
                            {{ $__("Overridden:") }}
                            {{ forcedText(entry) }}
                        </div>
                        <div
                            v-if="entry.checkout?.onsite_checkout"
                            class="checkout-onsite"
                        >
                            {{ $__("On-site checkout") }}
                        </div>
                        <div
                            v-for="(message, i) in checkoutMessagesOf(entry)"
                            :key="i"
                            class="checkout-message"
                        >
                            <i class="fa fa-info-circle"></i>
                            {{ message }}
                        </div>
                    </td>
                </tr>
            </tbody>
        </table>
    </div>
</template>

<script>
import { $__ } from "@koha-vue/i18n";
import { checkoutMessages } from "./checkout-messages.js";

function formatDateTime(value) {
    if (!value) return "";
    return typeof $date === "function"
        ? $date(value, { withtime: true })
        : value;
}

export default {
    props: {
        checkouts: {
            type: Array,
            default: () => [],
        },
        libraryName: {
            type: Function,
            default: id => id,
        },
        audioAlerts: {
            type: Boolean,
            default: false,
        },
        // The fast cataloging link of an unknown barcode, if the user can
        // add records with fast cataloging
        fastCatalogingUrl: {
            type: Function,
            default: null,
        },
    },
    emits: ["fast-cataloging"],
    setup(props) {
        function biblio(entry) {
            return entry.checkout?.item?.biblio || null;
        }

        function rowClass(entry) {
            switch (entry._status) {
                case "checked_out":
                    return "checkout-success";
                case "error":
                case "dismissed":
                    return "checkout-failed";
                case "blocked":
                case "pending_confirmation":
                    return "warn";
                default:
                    return "";
            }
        }

        // The payloads come from the blockers, or from the warnings when the
        // overridden blockers were reported along with confirmations
        function forcedText(entry) {
            const forced = Object.fromEntries(
                entry._forced.map(key => [
                    key,
                    entry._blockers[key] ?? entry._warnings[key],
                ])
            );
            return checkoutMessages(forced, {
                libraryName: props.libraryName,
            })
                .map(message => message.text)
                .join(" ");
        }

        // What happened while checking out (messages of the checkout)
        function checkoutMessagesOf(entry) {
            return (entry.checkout?.messages || [])
                .map(message => {
                    if (message.message !== "due_date_reduced") return null;
                    const reason = message.payload?.reason;
                    if (reason === "high_holds")
                        return $__(
                            "Due date reduced: the item is in high demand."
                        );
                    if (reason === "booked_to_another")
                        return $__(
                            "Due date reduced: the item is booked for another patron."
                        );
                    return $__("Due date reduced.");
                })
                .filter(Boolean);
        }

        return {
            biblio,
            rowClass,
            forcedText,
            checkoutMessagesOf,
            formatDateTime,
        };
    },
};
</script>
