// The demo story's current-account history, deposits, contact-centre notes,
// the lending product and a sample settlement letter.
// Deliberately messy: the same loan shows up three ways, the payment changed,
// two payments bounced, names and NICs differ per system, and the key clues are free text.
//
//   C-1042 Kavin    – pays Lanka Bright Finance for a land loan (LN/KUR/0442) since Nov 2019:
//                     LKR 82,500 by standing order, then LKR 88,000 by CEFT after a rate reset (Jul 2023),
//                     two cash payments at the Kurunegala branch, two bounced payments in 2021.
//                     Paying a mason by LankaQR ("slab concrete 2nd payment"), buying tiles/hardware (cards),
//                     FD of LKR 3M maturing on 23 Nov, and a call-centre note about wanting a housing loan.
//   C-4410 Nadeesha – pays the same finance company LKR 88,000 a month, but the reference is a vehicle lease.
//                     One tile purchase. Her call-centre note is about vehicle insurance. → no lead.
// All company names are fictional.

function ym(int y, int m) returns string {
    return string `${y}-${m < 10 ? "0" : ""}${m}`;
}

function acct(string id, string accountId, string date, string direction, string channel, string counterparty,
        string narration, decimal amount, string status = "POSTED") returns AccountTxn => {
    txnId: id,
    accountId: accountId,
    postedAt: date,
    direction: direction,
    channel: channel,
    counterparty: counterparty,
    narration: narration,
    amount: amount,
    status: status
};

function kavinAccountTxns() returns AccountTxn[] {
    AccountTxn[] list = [];
    string a = "SA-1042-01";
    int y = 2019;
    int m = 11;
    int n = 0;
    while y < 2026 || (y == 2026 && m <= 10) {
        string p = ym(y, m);
        n += 1;
        boolean beforeReset = y < 2023 || (y == 2023 && m < 7);
        list.push(acct(string `A1042-${n}-SAL`, a, p + "-25", "CREDIT", "SALARY", "NEXORA TECHNOLOGIES PVT LTD",
            "SAL CREDIT - NEXORA TECH PVT LTD", 380000));

        if p == "2024-03" || p == "2025-08" {
            // Paid in cash at the branch that month
            list.push(acct(string `A1042-${n}-LN`, a, p + "-02", "DEBIT", "CASH_WITHDRAWAL", "KURUNEGALA BRANCH",
                "CASH WDL KURUNEGALA BR 0442 - kavin ln pymt", 88000));
        } else if p == "2021-02" || p == "2021-09" {
            // Bounced, then paid 10 days later
            list.push(acct(string `A1042-${n}-RTN`, a, p + "-01", "DEBIT", "STANDING_ORDER", "LANKA BRIGHT FINANCE PLC",
                "SO 0023-LBRIGHT COLL A/C 7781 - RETURNED INSUFF FUNDS", 82500, "RETURNED"));
            list.push(acct(string `A1042-${n}-LN`, a, p + "-11", "DEBIT", "CEFT", "LANKA BRIGHT FINANCE PLC",
                "CEFT LBRIGHT FIN LATE PMT LN/KUR/0442", 82500));
        } else if beforeReset {
            list.push(acct(string `A1042-${n}-LN`, a, p + "-01", "DEBIT", "STANDING_ORDER", "LANKA BRIGHT FINANCE PLC",
                "SO 0023-LBRIGHT COLL A/C 7781", 82500));
        } else {
            list.push(acct(string `A1042-${n}-LN`, a, p + "-01", "DEBIT", "CEFT", "LANKA BRIGHT FINANCE PLC",
                "CEFT LANKA BRIGHT FIN PLC REF LN/KUR/0442", 88000));
        }

        // A mason being paid by QR: the most telling clue is a person's free-text note
        if p == "2026-08" {
            list.push(acct(string `A1042-${n}-QR`, a, p + "-09", "DEBIT", "LANKAQR", "R.M. BANDARA",
                "LANKAQR R.M. BANDARA - column work", 95000));
        } else if p == "2026-09" {
            list.push(acct(string `A1042-${n}-QR`, a, p + "-14", "DEBIT", "LANKAQR", "R.M. BANDARA",
                "LANKAQR R.M. BANDARA - slab concrete 2nd payment", 150000));
        } else if p == "2026-10" {
            list.push(acct(string `A1042-${n}-QR`, a, p + "-18", "DEBIT", "LANKAQR", "R.M. BANDARA",
                "LANKAQR R.M. BANDARA - roof timber advance", 120000));
        }

        m += 1;
        if m > 12 {
            m = 1;
            y += 1;
        }
    }
    return list;
}

function nadeeshaAccountTxns() returns AccountTxn[] {
    AccountTxn[] list = [];
    string a = "SA-4410-01";
    int y = 2024;
    int m = 2;
    int n = 0;
    while y < 2026 || (y == 2026 && m <= 10) {
        string p = ym(y, m);
        n += 1;
        list.push(acct(string `A4410-${n}-SAL`, a, p + "-28", "CREDIT", "SALARY", "BLUEWAVE APPARELS LTD",
            "SAL CREDIT BLUEWAVE APPARELS", 245000));
        list.push(acct(string `A4410-${n}-LS`, a, p + "-05", "DEBIT", "STANDING_ORDER", "LANKA BRIGHT FINANCE PLC",
            "SO 0091-LBRIGHT COLL A/C 9920 LEASE VH/CAB-221", 88000));
        m += 1;
        if m > 12 {
            m = 1;
            y += 1;
        }
    }
    return list;
}

function seedAccountTxns() returns map<AccountTxn[]> => {
    "C-1042": kavinAccountTxns(),
    "C-4410": nadeeshaAccountTxns()
};

function seedDeposits() returns map<FixedDeposit[]> => {
    "C-1042": [
        {depositId: "D-5531", holderName: "S. KAVIN", holderNic: "942345678V", principal: 3000000, ratePct: 9.5,
            maturesOn: "2026-11-23", onMaturity: "RENEW_PRINCIPAL_CREDIT_INTEREST"}
    ]
};

function seedContactNotes() returns map<ContactNote[]> => {
    "C-1042": [
        {noteId: "CN-88121", customerId: "C-1042", createdAt: "2025-04-02T09:14:00Z", channel: "BRANCH", agentId: "BR-NUG-07",
            text: "Kavin Sivakumar requested a replacement debit card. Lost wallet. Card blocked and reissued."},
        {noteId: "CN-90457", customerId: "C-1042", createdAt: "2026-09-12T15:41:00Z", channel: "CALL_CENTRE", agentId: "CC-031",
            text: "Cust Kavin Sivakumar (NIC 199423405678, 0771234567) called re housing loan rates. Building in Kurunegala, roof stage by Jan, cash tight. Will decide after FD matures. Asked if FD can be used without breaking it. Told him an RM will call back."}
    ],
    "C-4410": [
        {noteId: "CN-90512", customerId: "C-4410", createdAt: "2026-10-03T10:02:00Z", channel: "CALL_CENTRE", agentId: "CC-019",
            text: "Cust Nadeesha Fernando called re insurance renewal for vehicle CAB-221 (leased via Lanka Bright). Also asked to update mailing address to Panadura. Bathroom repair mentioned, no loan interest."}
    ]
};

final LendingProduct[] & readonly lendingProducts = [
    {
        productId: "HOME-925",
        name: "Home Loan 9.25%",
        brochureText: string `Own your dream home sooner. Home Loan at 9.25% p.a. (variable, reviewed annually).
Takeover facility available for borrowers of licensed finance companies with satisfactory repayment for the last 24 months.
Construction loans released in stages against an engineer's certificate. Maximum 70% of forced sale value.
Tenure up to 20 years. Existing fixed deposits can be pledged as additional security without being broken.
Processing fee 0.5%. Legal and valuation charges apply.`
    }
];

// What Kavin's app pre-fills as the "scanned" settlement letter (OCR text).
final string & readonly sampleSettlementLetter = string `LANKA BRIGHT FINANCE PLC
Kurunegala Branch · 14 Colombo Road, Kurunegala

Date: 10.11.2026
Mr. S. Kavin
Loan No: LN/KUR/0442

LOAN SETTLEMENT QUOTATION
Capital outstanding                     Rs. 4,612,340.55
Interest up to 15.11.2026                Rs.    31,870.00
Early settlement charge                  3% on capital outstanding
This quotation is valid till 30.11.2026. Payment by bank draft only.`;
