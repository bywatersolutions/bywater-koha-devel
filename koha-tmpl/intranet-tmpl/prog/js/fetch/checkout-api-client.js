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
            // The caller handles the 403 (blockers) and 412 (confirmations)
            // responses, from the thrown error's status and body
            create: (body, { confirmation, overrides } = {}) =>
                this.httpClient.post({
                    endpoint:
                        "checkouts" +
                        (confirmation
                            ? `?confirmation=${encodeURIComponent(confirmation)}`
                            : ""),
                    body,
                    headers: {
                        "x-koha-embed": "item,item.biblio",
                        ...(overrides?.length
                            ? { "x-koha-override": overrides.join(",") }
                            : {}),
                    },
                    mark_submitting: false,
                    config,
                }),
        };
    }
}

export default CheckoutAPIClient;
