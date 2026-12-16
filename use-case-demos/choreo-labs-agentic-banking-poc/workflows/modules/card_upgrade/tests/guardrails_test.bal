// The code checks that override the agent: which card already gets the offer, which needs an upgrade on the same
// network (GAP) or a card on another network (SWITCH), and the saving code works out itself.

import ballerina/test;

final PromotionTerms freshLane = {promoId: "NOV26-FRESHLANE-SAT", merchant: "FreshLane Market", days: ["Saturday"],
    minSpend: 10000d, eligibleCards: ["Nova Platinum or Nova Infinite credit card"], discountPct: 20d,
    maxDiscountPerBill: 3000d, flatDiscount: (), summary: "20% off on Saturdays"};

isolated function testCard(string network, string tier) returns CardProfile =>
    {customerToken: "CUST-TEST", cardToken: "CARD-TEST", network, tier, cardType: "CREDIT"};

@test:Config {}
function platinumAlreadyQualifies() {
    test:assertTrue(cardQualifies(testCard("NOVA", "PLATINUM"), freshLane));
    test:assertTrue(cardQualifies(testCard("NOVA", "INFINITE"), freshLane));
}

@test:Config {}
function goldOnTheSameNetworkIsAGap() {
    CardProfile gold = testCard("NOVA", "GOLD");
    test:assertFalse(cardQualifies(gold, freshLane));
    test:assertTrue(networkAccepted(gold, freshLane), "same network: an upgrade fixes it (GAP)");
}

@test:Config {}
function anotherNetworkIsASwitch() {
    CardProfile orbit = testCard("ORBIT", "PLATINUM");
    test:assertFalse(cardQualifies(orbit, freshLane));
    test:assertFalse(networkAccepted(orbit, freshLane), "other network: needs a new card (SWITCH)");
}

@test:Config {}
function savingIsCappedPerBill() {
    SavingEstimate s = estimatePromoSaving(18000d, 20d, 3000d, 10000d, 4);
    test:assertEquals(s.perVisit, 3000d, "20% of 18,000 is 3,600, capped at 3,000");
    test:assertEquals(s.perMonth, 12000d);
}

@test:Config {}
function billBelowTheMinimumSavesNothing() {
    SavingEstimate s = estimatePromoSaving(8000d, 20d, 3000d, 10000d, 4);
    test:assertEquals(s.perVisit, 0d);
    test:assertEquals(s.perMonth, 0d);
}

@test:Config {}
function cardNamesAreReadByCode() {
    test:assertEquals(tierFromCardName("Nova Platinum Credit"), "PLATINUM");
    test:assertEquals(networkFromCardName("Orbit Gold Credit"), "ORBIT");
}
