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
            // responses, so the response is returned as is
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
                    return_response: true,
                    return_error_response: true,
                    mark_submitting: false,
                }),
        };
    }
}

export default CheckoutAPIClient;
