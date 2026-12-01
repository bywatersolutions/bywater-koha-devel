import { $__ } from "@koha-vue/i18n";

// Texts for the blockers, confirmations and warnings of POST /checkouts.
// The keys and payloads are described in Koha::Item::Availability::Checkout.

function formatDate(value) {
    if (!value) return "";
    return typeof $date === "function" ? $date(value) : value;
}

function formatPrice(value) {
    const amount = Number(value);
    if (Number.isNaN(amount)) return value;
    return typeof amount.format_price === "function"
        ? amount.format_price()
        : amount.toFixed(2);
}

/**
 * Returns the message for a blocker, confirmation or warning.
 *
 * Payloads refer to other patrons by patron_id only; the patron itself
 * comes from the context (fetched from the API, so redacted when the user
 * is not allowed to see it).
 *
 * @param {string} key - The snake_case key
 * @param {*} payload - The key payload
 * @param {Object} context - { libraryName: id => name, patron: id => patron|null }
 * @returns {Object} { text, patron } where patron is { patron_id, patron }
 *   when the message refers to another patron
 */
export function checkoutMessage(
    key,
    payload,
    { libraryName = id => id, patron = () => null } = {}
) {
    const p = payload ?? {};
    const sub = (text, ...values) =>
        values.reduce((acc, value) => acc.replace("%s", value), text);

    const holdPatron =
        p.patron_id !== undefined
            ? { patron_id: p.patron_id, patron: patron(p.patron_id) }
            : null;

    switch (key) {
        // Patron
        case "statistical_patron":
            return { text: $__("This is a statistical patron.") };
        case "gone_no_address":
            return { text: $__("Patron's address is in doubt.") };
        case "card_lost":
            return { text: $__("Patron's card is lost.") };
        case "patron_expired":
            return { text: $__("Patron's card is expired.") };
        case "patron_debarred":
            return { text: $__("Patron is restricted.") };
        case "patron_debarred_until":
            return {
                text: sub(
                    $__("Patron has a restriction until %s."),
                    formatDate(payload)
                ),
            };
        case "patron_debarred_indefinitely":
            return { text: $__("Patron has an indefinite restriction.") };
        case "patron_has_overdues":
            return {
                text: sub(
                    $__("Patron has %s overdue item(s)."),
                    String(payload)
                ),
            };
        case "debt":
            return {
                text: sub(
                    $__("The patron has a debt of %s."),
                    formatPrice(payload)
                ),
            };
        case "debt_guarantees":
            return {
                text: sub(
                    $__(
                        "The patron's guarantees collectively have a debt of %s."
                    ),
                    formatPrice(payload)
                ),
            };
        case "debt_guarantors":
            return {
                text: sub(
                    $__(
                        "The patron's guarantors and their other guarantees collectively have a debt of %s."
                    ),
                    formatPrice(payload)
                ),
            };
        case "debt_linked_accounts":
            return {
                text: sub(
                    $__(
                        "The patron's linked accounts collectively have a debt of %s."
                    ),
                    formatPrice(payload)
                ),
            };
        case "too_many":
            if (p.reason === "NO_RULE_DEFINED") {
                return {
                    text: $__(
                        "No circulation rule is defined for this patron and itemtype combination."
                    ),
                };
            }
            return {
                text: sub(
                    p.reason === "TOO_MANY_ONSITE_CHECKOUTS"
                        ? $__(
                              "Too many on-site checked out. %s on-site checked out, only %s are allowed."
                          )
                        : $__(
                              "Too many checked out. %s checked out, only %s are allowed."
                          ),
                    String(p.count),
                    String(p.max_allowed)
                ),
            };
        case "patron_cant":
            return {
                text: $__(
                    "This patron can't check out this item per library circulation policy."
                ),
            };
        case "patron_not_same_branch":
            return {
                text: sub(
                    $__("This patron is from a different library (%s)."),
                    libraryName(payload)
                ),
            };
        case "age_restriction":
            return {
                text: sub($__("Age restriction %s."), String(payload)),
            };

        // Item
        case "unknown_barcode":
            return { text: $__("The barcode was not found.") };
        case "not_for_loan":
            return {
                text: p.itemtype
                    ? $__("Item type not for loan.")
                    : $__("Item not for loan."),
            };
        case "not_for_loan_forcing":
            return {
                text: p.itemtype
                    ? $__("Item type is normally not for loan.")
                    : $__("Item is normally not for loan."),
            };
        case "withdrawn":
            return { text: $__("Item has been withdrawn.") };
        case "item_restricted":
            return { text: $__("Item is restricted.") };
        case "item_lost":
            return {
                text: sub(
                    $__('This item has been lost with a status of "%s".'),
                    String(payload)
                ),
            };
        case "item_not_same_branch":
            return {
                text: sub(
                    $__(
                        "This item belongs to %s and cannot be checked out from this location."
                    ),
                    libraryName(p.library_id)
                ),
            };
        case "additional_materials":
            return {
                text: sub(
                    $__(
                        "Please confirm that the accompanying materials are present: %s"
                    ),
                    String(payload)
                ),
            };
        case "rental_charge":
            return {
                text: sub(
                    $__("Rental charge for this item: %s"),
                    formatPrice(payload)
                ),
            };
        case "high_holds":
            return {
                text: sub(
                    $__(
                        "High demand item. Loan period shortened to %s days (due %s)."
                    ),
                    String(p.duration),
                    formatDate(p.returndate)
                ),
            };
        case "supply_ill":
            return {
                text: $__(
                    "You're checking out a supply ILL to an ILL partner. The corresponding supply ILL will be marked as 'Loaned'."
                ),
            };

        // Current and past checkouts
        case "issued_to_another":
            return {
                text: $__("Item is checked out to another patron:"),
                patron: holdPatron,
            };
        case "return_impossible":
            return {
                text: sub(
                    $__("This item must be returned to %s."),
                    libraryName(p.library_id)
                ),
            };
        case "renew_issue":
            return {
                text: $__(
                    "Item is currently checked out to this patron. Renew?"
                ),
            };
        case "no_more_renewals":
            return { text: $__("No more renewals possible.") };
        case "no_renewal_for_onsite_checkouts":
            return {
                text: $__(
                    "This item can not be renewed, it's an on-site checkout."
                ),
            };
        case "current_checkout":
            return {
                text: $__("Patron has this title currently checked out."),
            };
        case "previous_checkout":
            return {
                text: $__("Patron has previously checked out this title."),
            };
        case "biblio_already_issued":
            return {
                text: $__(
                    "Patron has already checked out another item from this record."
                ),
            };

        // Holds, recalls and bookings
        case "reserved":
            return {
                text: sub(
                    $__("Item has been on hold since %s at %s for:"),
                    formatDate(p.hold_date),
                    libraryName(p.pickup_library_id)
                ),
                patron: holdPatron,
            };
        case "reserve_waiting":
            return {
                text: sub(
                    $__("Item has been waiting since %s at %s for:"),
                    formatDate(p.waiting_date),
                    libraryName(p.pickup_library_id)
                ),
                patron: holdPatron,
            };
        case "transferred":
            return {
                text: sub(
                    $__("Item is being transferred to %s, on hold for:"),
                    libraryName(p.pickup_library_id)
                ),
                patron: holdPatron,
            };
        case "processing":
            return {
                text: sub(
                    $__("Item is being processed at %s, on hold for:"),
                    libraryName(p.pickup_library_id)
                ),
                patron: holdPatron,
            };
        case "recalled":
            return { text: $__("Item has been recalled by another patron.") };
        case "recalled_in_transit":
            return {
                text: sub(
                    $__(
                        "Item has been recalled and is in transit for pickup at %s."
                    ),
                    libraryName(payload)
                ),
            };
        case "booked_early":
            return {
                text: $__(
                    "Patron has this item booked for checkout on a later date. Allow early collection?"
                ),
            };
        case "booked_to_another":
            return {
                text: p?.due_date
                    ? sub(
                          $__(
                              "The item is booked for another patron. The due date will be reduced to %s."
                          ),
                          formatDate(p.due_date)
                      )
                    : $__("The item is booked for another patron."),
            };
        case "booked_due_date_clash":
            return {
                text: $__(
                    "The due date falls within the next booking for this item. If you continue, the booking linked to this checkout will keep its original end date."
                ),
            };

        // Dates
        case "invalid_date":
            return {
                text: sub(
                    $__("Due date %s is in the past."),
                    formatDate(p.due_date)
                ),
            };
        case "no_open_days":
            return {
                text: $__(
                    "No open days found while calculating the due date. Check the library calendar."
                ),
            };

        // Warnings
        case "other_charges":
            return {
                text: sub(
                    $__("The patron has unpaid charges of %s."),
                    formatPrice(payload)
                ),
            };
        case "returned_from_another":
            return {
                text: $__(
                    "Item was checked out to another patron and will be returned automatically."
                ),
            };
        case "linked_account_hold_pickup":
            return {
                text: $__("The hold belongs to a linked account."),
            };
        case "booked":
            return { text: $__("The patron has a booking for this item.") };
        case "onsite_checkout_will_be_switched":
            return {
                text: $__(
                    "The on-site checkout will be switched to a regular checkout."
                ),
            };
        case "recall_for_patron":
            return {
                text: $__("This item fills a recall placed by this patron."),
            };

        default:
            return { text: key };
    }
}

/**
 * Turns a hash of keys and payloads into a list of messages.
 */
export function checkoutMessages(entries, context) {
    return Object.entries(entries || {})
        .sort(([a], [b]) => a.localeCompare(b))
        .map(([key, payload]) => ({
            key,
            ...checkoutMessage(key, payload, context),
        }));
}
