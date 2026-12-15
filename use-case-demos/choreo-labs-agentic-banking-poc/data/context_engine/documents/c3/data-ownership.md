# Data ownership and contacts

Which department owns each dataset in the curated layers, and whom to contact about it.

| Dataset | Curated tables | Owner | Contact |
|---|---|---|---|
| Card master (S1) | cards.card | Card Centre | card-centre-data@bank.example |
| Posted card transactions (S2) | cards.card_transaction | Card Centre | card-centre-data@bank.example |
| Card product catalog (S3) | cards.product | Card Centre | card-products@bank.example |
| Merchant aliases (S7) | cards.merchant | Data team with Cards Marketing | merchant-aliases@bank.example |
| Promotions and tiers (S4) | marketing.promotion, marketing.promotion_tier | Cards Marketing and Partnerships | cards-marketing@bank.example |
| Offer history (S8) | marketing.offer_history | Cards Marketing and Partnerships | cards-marketing@bank.example |
| Customer master, CIF (S5) | core.customer | Core banking (Retail operations) | retail-ops-data@bank.example |
| Deposit accounts (S9) | core.account | Core banking (Retail operations) | retail-ops-data@bank.example |
| Account transactions (S10) | core.account_transaction | Core banking (Retail operations) | retail-ops-data@bank.example |
| Fixed deposits (S11) | core.fixed_deposit | Core banking (Retail operations) | retail-ops-data@bank.example |
| Standing orders (S12) | core.standing_order | Core banking (Retail operations) | retail-ops-data@bank.example |
| Loans (S13) | lending.loan | Credit and Lending | lending-data@bank.example |
| Loan repayments (S14) | lending.loan_repayment | Credit and Lending | lending-data@bank.example |
| Loan applications (S15) | lending.loan_application | Credit and Lending | lending-data@bank.example |
| Contact consent (S6) | not stored; read live | Customer Experience | cx-consent@bank.example |
| Pseudonym vault | vault.pseudonyms | Data platform team with Security | data-platform@bank.example |

The Context Engine holds every curated record above except transactions and repayments (S2, S10, S14) and consent (S6).
