// The demo story: its customers, their cards and card purchases, and the promotions.
// Deliberately messy: merchant strings vary, names are stored differently per
// system, and promotions are free text.
//
// Ten customers and their raw card transactions (messy statement strings). When marketing
// introduces the FreshLane offer (20% on Saturdays, Nova Platinum/Infinite credit, min LKR 10,000, max LKR 3,000),
// the agent queries the raw transactions itself: first the merchant strings that are FreshLane, then the
// cardholders with a Saturday habit and a typical bill ≥ 10,000. That shortlists 6; NOT SHORTLISTED below
// means the query left them out, so they never reach the AI. Expected:
//   C-1042 Kavin    – Nova GOLD.      FreshLane Saturdays ~13k → GAP, eligible → upgrade offer (~LKR 2,600 a visit)
//   C-2077 Dilani   – Nova PLATINUM.  FreshLane Saturdays ~15k → QUALIFIES → reminder
//   C-3301 Ruwan    – Nova CLASSIC.   Homemart Saturdays, FreshLane Express on random weekdays → NOT SHORTLISTED
//   C-4410 Nadeesha – Nova CLASSIC.   GreenBasket, no regular day → NOT SHORTLISTED
//   C-5120 Tharindu – Nova GOLD.      FreshLane Saturdays but ~6,500 a bill (below the 10,000 minimum) → NOT SHORTLISTED
//   C-5233 Fathima  – Orbit GOLD. FreshLane Saturdays ~14k, but the offer is Nova-only → SWITCH: pre-approved Nova Platinum
//   C-5347 Arjun    – Nova GOLD.      FreshLane on Sundays, not Saturdays → NOT SHORTLISTED
//   C-5458 Shanika  – Nova INFINITE.  FreshLane Saturdays ~18k → QUALIFIES → reminder
//   C-5561 Malik    – Nova GOLD.      FreshLane Saturdays ~11k → GAP, but the bank says not eligible (2 years) → nothing sent
//   C-5672 Priya    – Nova GOLD.      FreshLane Saturdays ~16k → GAP, eligible → upgrade offer
// Customers with accounts, deposits and loans (see data_story_accounts.bal)
//   C-1042 Kavin    – building a house on a 16% finance-company loan → loan takeover lead.
//   C-4410 Nadeesha – pays the same finance company the same amount, but it's a vehicle lease → no lead (decoy).

function storyCustomers() returns map<Customer> => {
    "C-1042": {customerId: "C-1042", fullName: "Kavin Sivakumar", nic: "199423400008", mobile: "+94001234567", city: "Colombo", tenureYears: 6},
    "C-2077": {customerId: "C-2077", fullName: "Dilani Perera", nic: "198856700004", mobile: "+94002223344", city: "Rajagiriya", tenureYears: 9},
    "C-3301": {customerId: "C-3301", fullName: "Ruwan Jayasinghe", nic: "200011200004", mobile: "+94005556677", city: "Maharagama", tenureYears: 1},
    "C-4410": {customerId: "C-4410", fullName: "Nadeesha Fernando", nic: "199057800004", mobile: "+94009988776", city: "Panadura", tenureYears: 4},
    "C-5120": {customerId: "C-5120", fullName: "Tharindu Silva", nic: "199512300000", mobile: "+94001110001", city: "Dehiwala", tenureYears: 5},
    "C-5233": {customerId: "C-5233", fullName: "Fathima Rizwan", nic: "198934500002", mobile: "+94001110002", city: "Wellawatte", tenureYears: 7},
    "C-5347": {customerId: "C-5347", fullName: "Arjun Rajapakse", nic: "199245600003", mobile: "+94001110003", city: "Battaramulla", tenureYears: 4},
    "C-5458": {customerId: "C-5458", fullName: "Shanika Gunawardena", nic: "198556700004", mobile: "+94001110004", city: "Colombo", tenureYears: 11},
    "C-5561": {customerId: "C-5561", fullName: "Malik Hameed", nic: "199867800005", mobile: "+94001110005", city: "Kandy", tenureYears: 2},
    "C-5672": {customerId: "C-5672", fullName: "Priya Navaratnam", nic: "199178100006", mobile: "+94001110006", city: "Nugegoda", tenureYears: 8}
};

function storyCards() returns map<Card> => {
    "C-1042": {cardId: "CC-77-1042", customerId: "C-1042", nameOnCard: "K SIVAKUMAR", maskedPan: "9901 **** **** 1042", network: "NOVA", tier: "GOLD", cardType: "CREDIT", creditLimit: 750000, missedPayments12m: 0},
    "C-2077": {cardId: "CC-41-2077", customerId: "C-2077", nameOnCard: "D PERERA", maskedPan: "9902 **** **** 2077", network: "NOVA", tier: "PLATINUM", cardType: "CREDIT", creditLimit: 1200000, missedPayments12m: 0},
    "C-3301": {cardId: "CC-12-3301", customerId: "C-3301", nameOnCard: "R JAYASINGHE", maskedPan: "9903 **** **** 3301", network: "NOVA", tier: "CLASSIC", cardType: "CREDIT", creditLimit: 150000, missedPayments12m: 1},
    "C-4410": {cardId: "CC-58-4410", customerId: "C-4410", nameOnCard: "N FERNANDO", maskedPan: "9904 **** **** 4410", network: "NOVA", tier: "CLASSIC", cardType: "CREDIT", creditLimit: 300000, missedPayments12m: 0},
    "C-5120": {cardId: "CC-61-5120", customerId: "C-5120", nameOnCard: "T SILVA", maskedPan: "9901 **** **** 5120", network: "NOVA", tier: "GOLD", cardType: "CREDIT", creditLimit: 500000, missedPayments12m: 0},
    "C-5233": {cardId: "CC-62-5233", customerId: "C-5233", nameOnCard: "F RIZWAN", maskedPan: "9951 **** **** 5233", network: "ORBIT", tier: "GOLD", cardType: "CREDIT", creditLimit: 650000, missedPayments12m: 0},
    "C-5347": {cardId: "CC-63-5347", customerId: "C-5347", nameOnCard: "A RAJAPAKSE", maskedPan: "9902 **** **** 5347", network: "NOVA", tier: "GOLD", cardType: "CREDIT", creditLimit: 600000, missedPayments12m: 0},
    "C-5458": {cardId: "CC-64-5458", customerId: "C-5458", nameOnCard: "S GUNAWARDENA", maskedPan: "9903 **** **** 5458", network: "NOVA", tier: "INFINITE", cardType: "CREDIT", creditLimit: 2500000, missedPayments12m: 0},
    "C-5561": {cardId: "CC-65-5561", customerId: "C-5561", nameOnCard: "M HAMEED", maskedPan: "9904 **** **** 5561", network: "NOVA", tier: "GOLD", cardType: "CREDIT", creditLimit: 400000, missedPayments12m: 0},
    "C-5672": {cardId: "CC-66-5672", customerId: "C-5672", nameOnCard: "P NAVARATNAM", maskedPan: "9901 **** **** 5672", network: "NOVA", tier: "GOLD", cardType: "CREDIT", creditLimit: 900000, missedPayments12m: 0}
};

function tx(string id, string cardId, string date, string weekday, string merchant, decimal amount) returns CardTxn => {
    txnId: id,
    cardId: cardId,
    postedAt: date + "T10:30:00Z",
    weekday: weekday,
    merchantRaw: merchant,
    amount: amount,
    currency: "LKR"
};

function storyCardTxns() returns map<CardTxn[]> => {
    "C-1042": [
        tx("T1042-01", "CC-77-1042", "2026-09-19", "Saturday", "POS 4421 FRESHLANE MKT NUGEGODA 03", 12850),
        tx("T1042-02", "CC-77-1042", "2026-09-21", "Monday", "TUKGO FOOD COLOMBO", 2300),
        tx("T1042-03", "CC-77-1042", "2026-09-26", "Saturday", "FRESHLANE MARKET - NUGEGODA", 13420),
        tx("T1042-04", "CC-77-1042", "2026-10-01", "Thursday", "SWIFTRIDE *TRIP SWIFTRIDE.LK", 1450),
        tx("T1042-05", "CC-77-1042", "2026-10-03", "Saturday", "FLM*FRESHLANE NUGE", 11980),
        tx("T1042-06", "CC-77-1042", "2026-10-07", "Wednesday", "FRESHLANE EXPRESS KIRULAPONE", 2150),
        tx("T1042-07", "CC-77-1042", "2026-10-10", "Saturday", "FRESHLANE MARKET NUGEGODA COL", 14100),
        tx("T1042-08", "CC-77-1042", "2026-10-14", "Wednesday", "SIGNAL TELECOM BILL PMT", 4890),
        tx("T1042-09", "CC-77-1042", "2026-10-17", "Saturday", "POS 4421 FRESHLANE MKT NUGEGODA 03", 12600),
        tx("T1042-10", "CC-77-1042", "2026-10-20", "Tuesday", "MERIDIAN FUEL HAVELOCK RD", 9000),
        tx("T1042-11", "CC-77-1042", "2026-10-24", "Saturday", "FRESHLANE MARKET - NUGEGODA", 13050),
        tx("T1042-12", "CC-77-1042", "2026-10-28", "Wednesday", "TUKGO FOOD COLOMBO", 2650),
        tx("T1042-13", "CC-77-1042", "2026-10-31", "Saturday", "FLM*FRESHLANE NUGE", 13760),
        tx("T1042-14", "CC-77-1042", "2026-11-04", "Wednesday", "PALMGROVE GRAND COLOMBO", 42000),
        tx("T1042-15", "CC-77-1042", "2026-11-07", "Saturday", "FRESHLANE MARKET NUGEGODA COL", 12940),
        // Lending signals: a house being built in Kurunegala
        tx("T1042-16", "CC-77-1042", "2026-08-16", "Sunday", "SUMANADASA HARDWARE KURUNEGALA", 48500),
        tx("T1042-17", "CC-77-1042", "2026-09-06", "Sunday", "ISLAND TILES KURUNEGALA", 186000),
        tx("T1042-18", "CC-77-1042", "2026-09-27", "Sunday", "SUMANADASA HARDWARE KURUNEGALA", 72300),
        tx("T1042-19", "CC-77-1042", "2026-10-15", "Thursday", "KURU BUILDING MATERIALS PVT LTD", 64800),
        tx("T1042-20", "CC-77-1042", "2026-11-01", "Sunday", "SUMANADASA HARDWARE KURUNEGALA", 39900)
    ],
    "C-2077": [
        tx("T2077-01", "CC-41-2077", "2026-09-19", "Saturday", "FRESHLANE MARKET RAJAGIRIYA", 15200),
        tx("T2077-02", "CC-41-2077", "2026-09-26", "Saturday", "POS 8812 FRESHLANE MKT RAJAGIRIYA", 16450),
        tx("T2077-03", "CC-41-2077", "2026-10-03", "Saturday", "FLM*FRESHLANE RAJAG", 14900),
        tx("T2077-04", "CC-41-2077", "2026-10-09", "Friday", "THREADLINE ALEXANDRA PL", 8750),
        tx("T2077-05", "CC-41-2077", "2026-10-17", "Saturday", "FRESHLANE MARKET RAJAGIRIYA", 15800),
        tx("T2077-06", "CC-41-2077", "2026-10-24", "Saturday", "POS 8812 FRESHLANE MKT RAJAGIRIYA", 15350),
        tx("T2077-07", "CC-41-2077", "2026-10-31", "Saturday", "FRESHLANE MARKET RAJAGIRIYA", 16900),
        tx("T2077-08", "CC-41-2077", "2026-11-07", "Saturday", "FLM*FRESHLANE RAJAG", 15100)
    ],
    "C-3301": [
        tx("T3301-01", "CC-12-3301", "2026-09-19", "Saturday", "HOMEMART MAHARAGAMA", 9100),
        tx("T3301-02", "CC-12-3301", "2026-09-21", "Monday", "FRESHLANE EXPRESS MAHARAGAMA", 3200),
        tx("T3301-03", "CC-12-3301", "2026-10-01", "Thursday", "FRESHLANE EXPRESS MAHARAGAMA", 4650),
        tx("T3301-04", "CC-12-3301", "2026-10-03", "Saturday", "HOMEMART STORES MHRG", 8800),
        tx("T3301-05", "CC-12-3301", "2026-10-07", "Wednesday", "FRESHLANE EXPRESS MAHARAGAMA", 2900),
        tx("T3301-06", "CC-12-3301", "2026-10-17", "Saturday", "HOMEMART MAHARAGAMA", 9650),
        tx("T3301-07", "CC-12-3301", "2026-10-20", "Tuesday", "FRESHLANE EXPRESS MAHARAGAMA", 3800),
        tx("T3301-08", "CC-12-3301", "2026-10-23", "Friday", "FRESHLANE EXPRESS MAHARAGAMA", 5100),
        tx("T3301-09", "CC-12-3301", "2026-10-31", "Saturday", "HOMEMART STORES MHRG", 9300),
        tx("T3301-10", "CC-12-3301", "2026-11-07", "Saturday", "HOMEMART MAHARAGAMA", 8950)
    ],
    "C-4410": [
        tx("T4410-01", "CC-58-4410", "2026-09-22", "Tuesday", "GREENBASKET PANADURA", 6400),
        tx("T4410-02", "CC-58-4410", "2026-10-04", "Sunday", "GREENBASKET PANADURA", 7150),
        tx("T4410-03", "CC-58-4410", "2026-10-11", "Sunday", "ISLAND TILES PANADURA", 18500),
        tx("T4410-04", "CC-58-4410", "2026-10-19", "Monday", "MERIDIAN FUEL PANADURA", 8000),
        tx("T4410-05", "CC-58-4410", "2026-10-30", "Friday", "GREENBASKET PANADURA", 5900)
    ],
    "C-5120": [
        tx("T5120-01", "CC-61-5120", "2026-09-19", "Saturday", "FRESHLANE MARKET DEHIWALA", 7200),
        tx("T5120-02", "CC-61-5120", "2026-09-26", "Saturday", "FLM*FRESHLANE DEHI", 6340),
        tx("T5120-03", "CC-61-5120", "2026-10-02", "Friday", "THREADLINE CITY CENTRE", 4300),
        tx("T5120-04", "CC-61-5120", "2026-10-03", "Saturday", "POS 2210 FRESHLANE MKT DEHIWALA 01", 5800),
        tx("T5120-05", "CC-61-5120", "2026-10-10", "Saturday", "FRESHLANE MARKET DEHIWALA", 7000),
        tx("T5120-06", "CC-61-5120", "2026-10-17", "Saturday", "FLM*FRESHLANE DEHI", 5870),
        tx("T5120-07", "CC-61-5120", "2026-10-21", "Wednesday", "MERIDIAN FUEL GALLE RD", 6000),
        tx("T5120-08", "CC-61-5120", "2026-10-31", "Saturday", "POS 2210 FRESHLANE MKT DEHIWALA 01", 6630),
        tx("T5120-09", "CC-61-5120", "2026-11-07", "Saturday", "FRESHLANE MARKET DEHIWALA", 7140)
    ],
    "C-5233": [
        tx("T5233-01", "CC-62-5233", "2026-09-26", "Saturday", "FRESHLANE MARKET WELLAWATTE", 12790),
        tx("T5233-02", "CC-62-5233", "2026-10-03", "Saturday", "FLM*FRESHLANE WELLA", 13920),
        tx("T5233-03", "CC-62-5233", "2026-10-08", "Thursday", "TUKGO FOOD COLOMBO", 2600),
        tx("T5233-04", "CC-62-5233", "2026-10-17", "Saturday", "POS 7781 FRESHLANE MKT WELLAWATTE 02", 13320),
        tx("T5233-05", "CC-62-5233", "2026-10-24", "Saturday", "FRESHLANE MARKET WELLAWATTE", 14370),
        tx("T5233-06", "CC-62-5233", "2026-10-29", "Thursday", "SIGNAL TELECOM BILL PMT", 5200),
        tx("T5233-07", "CC-62-5233", "2026-10-31", "Saturday", "FLM*FRESHLANE WELLA", 12700),
        tx("T5233-08", "CC-62-5233", "2026-11-07", "Saturday", "POS 7781 FRESHLANE MKT WELLAWATTE 02", 14420)
    ],
    "C-5347": [
        tx("T5347-01", "CC-63-5347", "2026-09-20", "Sunday", "FRESHLANE MARKET BATTARAMULLA", 12690),
        tx("T5347-02", "CC-63-5347", "2026-09-27", "Sunday", "FLM*FRESHLANE BATT", 12550),
        tx("T5347-03", "CC-63-5347", "2026-10-04", "Sunday", "POS 3302 FRESHLANE MKT BATTARAMULLA 01", 11010),
        tx("T5347-04", "CC-63-5347", "2026-10-15", "Thursday", "SWIFTRIDE *TRIP SWIFTRIDE.LK", 1800),
        tx("T5347-05", "CC-63-5347", "2026-10-18", "Sunday", "FRESHLANE MARKET BATTARAMULLA", 12550),
        tx("T5347-06", "CC-63-5347", "2026-10-25", "Sunday", "FLM*FRESHLANE BATT", 10970),
        tx("T5347-07", "CC-63-5347", "2026-11-01", "Sunday", "POS 3302 FRESHLANE MKT BATTARAMULLA 01", 11480),
        tx("T5347-08", "CC-63-5347", "2026-11-08", "Sunday", "FRESHLANE MARKET BATTARAMULLA", 12470)
    ],
    "C-5458": [
        tx("T5458-01", "CC-64-5458", "2026-09-19", "Saturday", "FRESHLANE MARKET CINNAMON GDNS", 16780),
        tx("T5458-02", "CC-64-5458", "2026-09-25", "Friday", "PALMGROVE GRAND COLOMBO", 23120),
        tx("T5458-03", "CC-64-5458", "2026-09-26", "Saturday", "FLM*FRESHLANE CINN", 18040),
        tx("T5458-04", "CC-64-5458", "2026-10-03", "Saturday", "POS 1105 FRESHLANE MKT COLOMBO 07", 18580),
        tx("T5458-05", "CC-64-5458", "2026-10-10", "Saturday", "FRESHLANE MARKET CINNAMON GDNS", 18710),
        tx("T5458-06", "CC-64-5458", "2026-10-17", "Saturday", "FLM*FRESHLANE CINN", 18670),
        tx("T5458-07", "CC-64-5458", "2026-10-23", "Friday", "PALMGROVE GRAND RESTAURANTS", 22340),
        tx("T5458-08", "CC-64-5458", "2026-10-24", "Saturday", "POS 1105 FRESHLANE MKT COLOMBO 07", 19200),
        tx("T5458-09", "CC-64-5458", "2026-10-30", "Friday", "PALMGROVE GRAND COLOMBO", 22630),
        tx("T5458-10", "CC-64-5458", "2026-10-31", "Saturday", "FRESHLANE MARKET CINNAMON GDNS", 16650),
        tx("T5458-11", "CC-64-5458", "2026-11-06", "Friday", "PALMGROVE GRAND RESTAURANTS", 21980),
        tx("T5458-12", "CC-64-5458", "2026-11-07", "Saturday", "FLM*FRESHLANE CINN", 18710)
    ],
    "C-5561": [
        tx("T5561-01", "CC-65-5561", "2026-09-19", "Saturday", "FRESHLANE MARKET KANDY", 10890),
        tx("T5561-02", "CC-65-5561", "2026-09-26", "Saturday", "FLM*FRESHLANE KANDY", 11630),
        tx("T5561-03", "CC-65-5561", "2026-10-03", "Saturday", "POS 6620 FRESHLANE MKT KANDY 01", 11270),
        tx("T5561-04", "CC-65-5561", "2026-10-10", "Saturday", "FRESHLANE MARKET KANDY", 10850),
        tx("T5561-05", "CC-65-5561", "2026-10-12", "Monday", "HOMEMART KANDY", 5400),
        tx("T5561-06", "CC-65-5561", "2026-10-17", "Saturday", "FLM*FRESHLANE KANDY", 12210),
        tx("T5561-07", "CC-65-5561", "2026-10-24", "Saturday", "POS 6620 FRESHLANE MKT KANDY 01", 11940)
    ],
    "C-5672": [
        tx("T5672-01", "CC-66-5672", "2026-09-16", "Wednesday", "TUKGO FOOD COLOMBO", 2570),
        tx("T5672-02", "CC-66-5672", "2026-09-19", "Saturday", "FRESHLANE MARKET NUGEGODA", 15300),
        tx("T5672-03", "CC-66-5672", "2026-09-26", "Saturday", "FLM*FRESHLANE NUGE", 16590),
        tx("T5672-04", "CC-66-5672", "2026-10-01", "Thursday", "FRESHLANE EXPRESS KIRULAPONE", 1900),
        tx("T5672-05", "CC-66-5672", "2026-10-03", "Saturday", "POS 4421 FRESHLANE MKT NUGEGODA 03", 16400),
        tx("T5672-06", "CC-66-5672", "2026-10-07", "Wednesday", "TUKGO FOOD COLOMBO", 2790),
        tx("T5672-07", "CC-66-5672", "2026-10-10", "Saturday", "FRESHLANE MARKET NUGEGODA", 17770),
        tx("T5672-08", "CC-66-5672", "2026-10-14", "Wednesday", "TUKGO FOOD COLOMBO", 2490),
        tx("T5672-09", "CC-66-5672", "2026-10-17", "Saturday", "FLM*FRESHLANE NUGE", 17200),
        tx("T5672-10", "CC-66-5672", "2026-10-21", "Wednesday", "TUKGO FOOD COLOMBO", 2910),
        tx("T5672-11", "CC-66-5672", "2026-10-24", "Saturday", "POS 4421 FRESHLANE MKT NUGEGODA 03", 15470),
        tx("T5672-12", "CC-66-5672", "2026-10-31", "Saturday", "FRESHLANE MARKET NUGEGODA", 18180),
        tx("T5672-13", "CC-66-5672", "2026-11-04", "Wednesday", "TUKGO FOOD COLOMBO", 2980),
        tx("T5672-14", "CC-66-5672", "2026-11-07", "Saturday", "FLM*FRESHLANE NUGE", 14810)
    ]
};

// The promotions catalog at the start of the demo (POST /admin/reset restores it). Each offer is free
// text, as the marketing team publishes it; the offer_reader agent reads it. The FreshLane offer is not
// here yet: the demo introduces it (samplePromotion below).
function seedPromotions() returns PromotionNotice[] => [
    {promoId: "NOV26-PALMGROVE-WKDY", month: "November 2026", merchant: "Palmgrove Hotels & Resorts",
     keywords: ["palmgrove", "hotel", "travel", "dining"],
     text: "Palmgrove Hotels & Resorts – 15% off room rates for stays from Monday to Thursday with any of our credit cards. Not valid on public holidays or with other offers."},
    {promoId: "NOV26-TUKGO-FOOD", month: "November 2026", merchant: "TukGo Food",
     keywords: ["tukgo", "food delivery", "food", "restaurant"],
     text: "TukGo Food – LKR 500 off on orders above LKR 3,000 with all Nova cards (credit and debit). Once per card per week."},
    {promoId: "NOV26-HOMEMART-WED", month: "November 2026", merchant: "Homemart",
     keywords: ["homemart", "supermarket", "grocery"],
     text: "Homemart – 10% off every Wednesday with Orbit credit cards. Minimum bill LKR 7,500. Maximum discount LKR 1,500."}
];

// The offer the demo introduces ("Introduce promotion" in the UI). Publishing it starts the
// promotion campaign workflow: the agent finds who it fits in the raw card transactions.
final NewPromotion & readonly samplePromotion = {
    promoId: "NOV26-FRESHLANE-SAT",
    month: "November 2026",
    merchant: "FreshLane Market",
    keywords: ["freshlane", "supermarket", "grocery"],
    text: "FreshLane Market – Enjoy 20% off your total bill every Saturday when you pay with your Nova Platinum or Nova Infinite credit card. Minimum bill value LKR 10,000. Maximum discount LKR 3,000 per bill. Valid from 1st to 30th November 2026."
};

// Pseudonyms for customers. The agent's queries over raw data return only these; the workflow turns
// one back into a customer with GET /refs/{ref}, which the agent's token can't call.
// The story customers' pseudonyms; customerRefs (data_population.bal) adds the population's.
final map<string> & readonly storyRefs = {
    "C-1042": "R-7Q2K", "C-2077": "R-3M8D", "C-3301": "R-9X4B", "C-4410": "R-2H6T", "C-5120": "R-5W1N",
    "C-5233": "R-8C7J", "C-5347": "R-4L9P", "C-5458": "R-6F3V", "C-5561": "R-1Z5R", "C-5672": "R-0K8S"
};


// The bank's card products.
final CardProduct[] & readonly cardProducts = [
    {productId: "NOVA-CLASSIC-CR", name: "Nova Classic Credit", network: "NOVA", tier: "CLASSIC", cardType: "CREDIT", annualFee: 2500, summary: "Entry credit card."},
    {productId: "NOVA-GOLD-CR", name: "Nova Gold Credit", network: "NOVA", tier: "GOLD", cardType: "CREDIT", annualFee: 5000, summary: "Everyday rewards."},
    {productId: "NOVA-PLAT-CR", name: "Nova Platinum Credit", network: "NOVA", tier: "PLATINUM", cardType: "CREDIT", annualFee: 12000, summary: "Supermarket and dining offers. First year free for pre-approved upgrades."},
    {productId: "NOVA-INF-CR", name: "Nova Infinite Credit", network: "NOVA", tier: "INFINITE", cardType: "CREDIT", annualFee: 35000, summary: "Premium travel benefits."},
    {productId: "ORB-GOLD-CR", name: "Orbit Gold Credit", network: "ORBIT", tier: "GOLD", cardType: "CREDIT", annualFee: 5000, summary: "Everyday rewards."},
    {productId: "ORB-PLAT-CR", name: "Orbit Platinum Credit", network: "ORBIT", tier: "PLATINUM", cardType: "CREDIT", annualFee: 12000, summary: "Supermarket and fuel offers."}
];
