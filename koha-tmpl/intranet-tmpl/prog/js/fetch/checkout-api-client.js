// The checkout page presents errors itself (in context, translated): the
// thrown error carries the status, the error_code and the response body
const config = { suppressDefaultErrorDialog: true };

export class CheckoutAPIClient {
    constructor(HttpClient) {
        this.httpClient = new HttpClient({
            baseURL: "/api/v1/",
        });
    }

    get checkouts() {
        return {
            get: id =>
                this.httpClient.get({
                    endpoint: "checkouts/" + id,
                    headers: {
                        "x-koha-embed": "item",
                    },
                }),
            /**
             * Check an item out. Resolves to { checkout, session }: the
             * created checkout and the checkout session token to pass on
             * the next checkout for the same patron.
             *
             * The caller handles the 403 (blockers) and 412 (confirmations)
             * responses, from the thrown error's status and body. The recall
             * is embedded in the `recalled` confirmation, so the caller knows
             * whether it can be reverted.
             */
            create: async (
                body,
                {
                    confirmation,
                    overrides,
                    hold_action,
                    recall_action,
                    remember_confirmations,
                    session,
                } = {}
            ) => {
                const query = new URLSearchParams();
                if (confirmation) query.set("confirmation", confirmation);
                if (remember_confirmations)
                    query.set("remember_confirmations", "true");
                if (hold_action) query.set("hold_action", hold_action);
                if (recall_action) query.set("recall_action", recall_action);
                const qs = query.toString();

                const response = await this.httpClient.post({
                    endpoint: "checkouts" + (qs ? `?${qs}` : ""),
                    body,
                    headers: {
                        "x-koha-embed": "item,item.biblio,recall",
                        ...(overrides?.length
                            ? { "x-koha-override": overrides.join(",") }
                            : {}),
                        ...(session
                            ? { "x-koha-checkout-session": session }
                            : {}),
                    },
                    mark_submitting: false,
                    return_response: true,
                    config,
                });

                return {
                    checkout: await response.json(),
                    session: response.headers.get("x-koha-checkout-session"),
                };
            },
        };
    }
}

export default CheckoutAPIClient;
