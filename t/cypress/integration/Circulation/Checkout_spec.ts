// End-to-end tests for the Vue checkout page (circ/checkout.pl).
//
// The data is created in the database through the plugin tasks and the
// outcome of each action is checked in the database too, so these tests
// exercise the page, the REST API and the circulation code together.

// The library the 'koha' user is logged in at
const LOGGED_IN_LIBRARY = "CPL";

// Objects to remove after each test, and SQL statements to run before
// they are removed
let cleanupObjects = [];
let cleanupQueries = [];

function cleanupLater(objects) {
    cleanupObjects.push(objects);
}

function cleanupQueryLater(sql, values) {
    cleanupQueries.push({ sql, values });
}

function dbQuery(sql, values = []) {
    return cy.task("query", { sql, values });
}

// Rows the checkout leaves behind for the item, which do not belong to any
// of the objects created by the tasks
function cleanupItemHistory(item) {
    cleanupQueryLater("DELETE FROM issues WHERE itemnumber=?", [item.item_id]);
    cleanupQueryLater("DELETE FROM old_issues WHERE itemnumber=?", [
        item.item_id,
    ]);
    cleanupQueryLater("DELETE FROM statistics WHERE itemnumber=?", [
        item.item_id,
    ]);
    cleanupQueryLater("DELETE FROM action_logs WHERE object=?", [item.item_id]);
}

// The patron the items are checked out to
function createPatron() {
    return cy
        .task("insertSamplePatron", {
            library: { library_id: LOGGED_IN_LIBRARY },
        })
        .then(objects => {
            cleanupLater({ patron: objects.patron });
            cleanupLater({ category: objects.category });
            return objects.patron;
        });
}

function createItem() {
    return cy.task("insertSampleBiblio", { item_count: 1 }).then(objects => {
        cleanupLater(objects);
        const item = objects.items[0];
        cleanupItemHistory(item);
        return { ...objects, item };
    });
}

// An item checked out to another patron
function createCheckout() {
    return cy.task("insertSampleCheckout").then(objects => {
        cleanupLater(objects);
        cleanupLater({
            category: { patron_category_id: objects.patron.category_id },
        });
        const item = objects.items[0];
        cleanupItemHistory(item);
        return { ...objects, item };
    });
}

// Sets system preferences through the API (so caches are cleared), and
// restores them after the test
let restorePrefs = {};
function setPrefs(prefs) {
    const variables = Object.keys(prefs);
    dbQuery(
        `SELECT variable, value FROM systempreferences WHERE variable IN (${variables.map(() => "?").join(",")})`,
        variables
    ).then(rows => {
        for (const { variable, value } of rows) {
            if (!(variable in restorePrefs)) restorePrefs[variable] = value;
        }
    });
    for (const [variable, value] of Object.entries(prefs)) {
        cy.set_syspref(variable, value);
    }
}

function visitCheckout(patron) {
    cy.visit(
        `/cgi-bin/koha/circ/checkout.pl?borrowernumber=${patron.patron_id}`
    );
    // The Vue app is mounted
    cy.get("#checkout-app #checkout-barcode").should("be.visible");
}

function checkout(barcode) {
    cy.get("#checkout-barcode").should("not.be.disabled").clear().type(barcode);
    cy.get("#checkout-app form.checkout-form button[type='submit']").click();
    return cy.wait("@checkout");
}

function checkoutModal() {
    return cy.get("#checkout-app .modal .modal-content");
}

function checkedOutTo(item) {
    return dbQuery("SELECT borrowernumber FROM issues WHERE itemnumber=?", [
        item.item_id,
    ]).then(rows => (rows.length ? rows[0].borrowernumber : null));
}

describe("Circulation - Check out", () => {
    beforeEach(() => {
        cleanupObjects = [];
        cleanupQueries = [];
        cy.login();
        cy.title().should("eq", "Koha staff interface");
        cy.intercept("POST", "/api/v1/checkouts*").as("checkout");
    });

    afterEach(() => {
        cy.then(() => {
            for (const [variable, value] of Object.entries(restorePrefs)) {
                cy.set_syspref(variable, value);
            }
            restorePrefs = {};
        });
        cy.then(() => {
            for (const { sql, values } of cleanupQueries) {
                dbQuery(sql, values);
            }
        });
        cy.then(() => cy.task("deleteSampleObjects", cleanupObjects));
    });

    it("checks out an item", () => {
        createPatron().then(patron => {
            createItem().then(({ item, biblio }) => {
                visitCheckout(patron);

                checkout(item.external_id)
                    .its("response.statusCode")
                    .should("eq", 201);

                cy.get("#checkouts-session-table tbody tr")
                    .should("have.length", 1)
                    .first()
                    .should("contain", item.external_id)
                    .and("contain", biblio.title)
                    .and("contain", "Checked out");
                checkoutModal().should("not.exist");
                cy.get("#checkout-app .alert-danger").should("not.exist");

                checkedOutTo(item).should("eq", patron.patron_id);

                // The input is ready for the next barcode
                cy.get("#checkout-barcode")
                    .should("have.value", "")
                    .and("have.focus");
            });
        });
    });

    it("shows an error for an unknown barcode", () => {
        const barcode = `UNKNOWN-${Date.now()}`;

        createPatron().then(patron => {
            visitCheckout(patron);
            checkout(barcode).its("response.statusCode").should("eq", 404);

            cy.get("#checkout-app .alert-danger")
                .should("be.visible")
                .and("contain", `No item with barcode: ${barcode}`);
            cy.get("#checkouts-session-table tbody tr")
                .first()
                .should("contain", "Not checked out");
            checkoutModal().should("not.exist");
        });
    });

    it("offers fast cataloging for an unknown barcode and checks the item out when back", () => {
        const barcode = `FAST-${Date.now()}`;
        const handoverKey = "koha.checkout.fast_cataloging";

        createPatron().then(patron => {
            createItem().then(({ item }) => {
                visitCheckout(patron);
                checkout(barcode).its("response.statusCode").should("eq", 404);

                cy.get("#checkouts-session-table tbody tr")
                    .first()
                    .find("a.fast-cataloging")
                    .should("contain", "Add record using fast cataloging")
                    .and("have.attr", "href")
                    .and("contain", "/cgi-bin/koha/cataloguing/addbiblio.pl?")
                    .and("contain", "frameworkcode=FA")
                    .and("contain", `barcode=${barcode}`)
                    .and("contain", `circborrowernumber=${patron.patron_id}`);

                cy.get("#checkouts-session-table a.fast-cataloging").click();
                cy.location("pathname").should(
                    "eq",
                    "/cgi-bin/koha/cataloguing/addbiblio.pl"
                );

                // The page hands its state over, not ready until the
                // cataloging is done
                cy.window().then(win => {
                    const handover = JSON.parse(
                        win.sessionStorage.getItem(handoverKey)
                    );
                    expect(handover.patron_id).to.eq(patron.patron_id);
                    expect(handover.barcode).to.eq(barcode);
                    expect(handover.ready).to.eq(false);
                });

                // An abandoned fast cataloging is not resumed, and is
                // forgotten
                visitCheckout(patron);
                cy.get("#checkouts-session-table tbody tr").should(
                    "have.length",
                    0
                );
                cy.window().then(win => {
                    expect(win.sessionStorage.getItem(handoverKey)).to.eq(null);
                });

                // The item is added, and the page cataloging returns to
                // marks the hand-over ready (see circulation.tt)
                dbQuery("UPDATE items SET barcode=? WHERE itemnumber=?", [
                    barcode,
                    item.item_id,
                ]);
                cy.window().then(win => {
                    win.sessionStorage.setItem(
                        handoverKey,
                        JSON.stringify({
                            patron_id: patron.patron_id,
                            barcode,
                            settings: {},
                            session: null,
                            ready: true,
                        })
                    );
                });
                cy.visit(
                    `/cgi-bin/koha/circ/checkout.pl?borrowernumber=${patron.patron_id}`
                );
                cy.wait("@checkout")
                    .its("response.statusCode")
                    .should("eq", 201);
                cy.get("#checkouts-session-table tbody tr")
                    .should("have.length", 1)
                    .first()
                    .should("contain", barcode)
                    .and("contain", "Checked out");
                checkedOutTo(item).should("eq", patron.patron_id);
            });
        });
    });

    it("asks for confirmation and checks out once confirmed", () => {
        createPatron().then(patron => {
            createCheckout().then(({ item, patron: other }) => {
                visitCheckout(patron);

                checkout(item.external_id)
                    .its("response.statusCode")
                    .should("eq", 412);

                checkoutModal()
                    .should("contain", "Please confirm checkout")
                    .and("contain", "Item is checked out to another patron")
                    .and("contain", other.cardnumber);
                cy.get("#checkout-barcode").should("be.disabled");
                checkedOutTo(item).should("eq", other.patron_id);

                cy.get("#checkout-app .modal button.approve").click();
                cy.wait("@checkout").then(({ request, response }) => {
                    expect(request.url).to.contain("confirmation=");
                    expect(response.statusCode).to.eq(201);
                });

                checkoutModal().should("not.exist");
                cy.get("#checkouts-session-table tbody tr")
                    .first()
                    .should("contain", "Checked out");
                checkedOutTo(item).should("eq", patron.patron_id);
            });
        });
    });

    it("does not check out when the confirmation is declined", () => {
        createPatron().then(patron => {
            createCheckout().then(({ item, patron: other }) => {
                visitCheckout(patron);

                checkout(item.external_id)
                    .its("response.statusCode")
                    .should("eq", 412);

                cy.get("#checkout-app .modal button.deny").click();

                checkoutModal().should("not.exist");
                cy.get("#checkouts-session-table tbody tr")
                    .first()
                    .should("contain", "Not checked out");
                cy.get("@checkout.all").should("have.length", 1);
                checkedOutTo(item).should("eq", other.patron_id);
                cy.get("#checkout-barcode").should("not.be.disabled");
            });
        });
    });

    it("overrides a blocker", () => {
        createPatron().then(patron => {
            createItem().then(({ item }) => {
                dbQuery("UPDATE items SET withdrawn=1 WHERE itemnumber=?", [
                    item.item_id,
                ]);

                visitCheckout(patron);

                checkout(item.external_id)
                    .its("response.statusCode")
                    .should("eq", 403);

                checkoutModal()
                    .should("contain", "Cannot check out")
                    .and("contain", "Item has been withdrawn.");
                checkedOutTo(item).should("eq", null);

                // The 'koha' user is a superlibrarian, so it has force_checkout
                cy.get("#checkout-app .modal button.approve")
                    .should("contain", "Override blocking and check out")
                    .click();
                cy.wait("@checkout").then(({ request, response }) => {
                    expect(request.headers).to.have.property(
                        "x-koha-override",
                        "withdrawn"
                    );
                    expect(response.statusCode).to.eq(201);
                });

                checkoutModal().should("not.exist");
                cy.get("#checkouts-session-table tbody tr")
                    .first()
                    .should("contain", "Checked out")
                    .and("contain", "Overridden: Item has been withdrawn.");
                checkedOutTo(item).should("eq", patron.patron_id);
            });
        });
    });

    it("checks out with the checkout settings, within a checkout session", () => {
        createPatron().then(patron => {
            createItem().then(({ item: first }) => {
                createItem().then(({ item: second }) => {
                    // The settings shown depend on the module policy
                    visitCheckout(patron);
                    setPrefs({
                        OnSiteCheckouts: "1",
                        OnSiteCheckoutAutoCheck: "0",
                    });
                    visitCheckout(patron);

                    cy.get("#checkout-onsite").should("not.be.checked").check();
                    checkout(first.external_id).then(
                        ({ request, response }) => {
                            expect(request.body.onsite_checkout).to.eq(true);
                            expect(response.statusCode).to.eq(201);
                            expect(response.body.onsite_checkout).to.eq(true);
                            expect(
                                response.headers["x-koha-checkout-session"]
                            ).to.be.a("string");
                        }
                    );
                    // Without OnSiteCheckoutAutoCheck, it is not kept
                    cy.get("#checkout-onsite").should("not.be.checked");

                    // The next checkout belongs to the same checkout session
                    checkout(second.external_id).then(
                        ({ request, response }) => {
                            expect(
                                request.headers["x-koha-checkout-session"]
                            ).to.be.a("string");
                            expect(request.body).not.to.have.property(
                                "onsite_checkout"
                            );
                            expect(response.statusCode).to.eq(201);
                        }
                    );
                    checkedOutTo(second).should("eq", patron.patron_id);
                });
            });
        });
    });

    it("reverts a waiting hold of another patron by default", () => {
        createPatron().then(patron => {
            createItem().then(({ item }) => {
                cy.task("insertSampleHold", {
                    item,
                    library_id: LOGGED_IN_LIBRARY,
                }).then(objects => {
                    cleanupLater(objects);
                    const hold = objects.hold;
                    dbQuery(
                        "UPDATE reserves SET found='W', priority=0, itemnumber=?, waitingdate=CURDATE() WHERE reserve_id=?",
                        [item.item_id, hold.hold_id]
                    );

                    visitCheckout(patron);
                    checkout(item.external_id)
                        .its("response.statusCode")
                        .should("eq", 412);

                    checkoutModal().should(
                        "contain",
                        "Please confirm checkout"
                    );
                    cy.get("#checkout-revert-hold").should("be.checked");
                    cy.get("#checkout-cancel-hold").should("not.be.checked");

                    cy.get("#checkout-app .modal button.approve").click();
                    cy.wait("@checkout").then(({ request, response }) => {
                        expect(request.url).to.contain("hold_action=revert");
                        expect(response.statusCode).to.eq(201);
                    });

                    checkedOutTo(item).should("eq", patron.patron_id);
                    dbQuery("SELECT found FROM reserves WHERE reserve_id=?", [
                        hold.hold_id,
                    ]).then(rows => {
                        expect(rows).to.have.length(1);
                        expect(rows[0].found).to.eq(null);
                    });
                });
            });
        });
    });

    it("remembers the confirmations for the patron", () => {
        createPatron().then(patron => {
            createCheckout().then(({ item: first }) => {
                createCheckout().then(({ item: second }) => {
                    visitCheckout(patron);
                    checkout(first.external_id)
                        .its("response.statusCode")
                        .should("eq", 412);

                    cy.get("#checkout-remember-confirmations").check();
                    cy.get("#checkout-app .modal button.approve").click();
                    cy.wait("@checkout").then(({ request, response }) => {
                        expect(request.url).to.contain(
                            "remember_confirmations=true"
                        );
                        expect(response.statusCode).to.eq(201);
                    });

                    // Checked out to another patron too: not asked again
                    checkout(second.external_id)
                        .its("response.statusCode")
                        .should("eq", 201);
                    checkoutModal().should("not.exist");
                    checkedOutTo(second).should("eq", patron.patron_id);
                });
            });
        });
    });

    it("offers an on-site checkout when blocked, with OnSiteCheckoutsForce", () => {
        createPatron().then(patron => {
            createItem().then(({ item }) => {
                // The patron can't check out
                dbQuery(
                    "UPDATE borrowers SET dateexpiry=DATE_SUB(CURDATE(), INTERVAL 1 DAY) WHERE borrowernumber=?",
                    [patron.patron_id]
                );
                visitCheckout(patron);
                setPrefs({
                    OnSiteCheckouts: "1",
                    OnSiteCheckoutsForce: "1",
                });
                visitCheckout(patron);

                checkout(item.external_id)
                    .its("response.statusCode")
                    .should("eq", 403);
                checkoutModal().should("contain", "Cannot check out");

                cy.get("#checkout-app .modal button.checkout-onsite").click();
                cy.wait("@checkout").then(({ request, response }) => {
                    expect(request.body.onsite_checkout).to.eq(true);
                    expect(response.statusCode).to.eq(201);
                });
                checkedOutTo(item).should("eq", patron.patron_id);
                cy.get("#checkouts-session-table tbody tr")
                    .first()
                    .should("contain", "On-site checkout");
            });
        });
    });

    it("offers to renew an item already checked out to the patron", () => {
        createPatron().then(patron => {
            createItem().then(({ item }) => {
                visitCheckout(patron);
                checkout(item.external_id)
                    .its("response.statusCode")
                    .should("eq", 201);

                checkout(item.external_id)
                    .its("response.statusCode")
                    .should("eq", 412);
                checkoutModal()
                    .should("contain", "Renew?")
                    .and("contain", "Yes, renew (Y)")
                    .and("contain", "No, don't renew (N)")
                    .and("not.contain", "Remember for the session");

                cy.get("#checkout-app .modal button.approve").click();
                cy.wait("@checkout")
                    .its("response.statusCode")
                    .should("eq", 201);
                dbQuery(
                    "SELECT renewals_count FROM issues WHERE itemnumber=?",
                    [item.item_id]
                ).then(rows => expect(rows[0].renewals_count).to.eq(1));
            });
        });
    });

    it("redirects to the legacy page without a patron", () => {
        cy.request({
            url: "/cgi-bin/koha/circ/checkout.pl",
            followRedirect: false,
        }).then(response => {
            expect(response.status).to.eq(302);
            expect(response.redirectedToUrl).to.contain(
                "/cgi-bin/koha/circ/circulation.pl"
            );
        });
    });
});
