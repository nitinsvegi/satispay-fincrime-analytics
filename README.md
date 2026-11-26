# Satispay FinCrime Analytics (dbt)

------------------------------------------------------------------------

## Overview

This project builds a wallet debt reporting layer for **Satispay FinCrime** using **dbt** and **Google BigQuery**.

It addresses two business challenges: identifying the longest consecutive period of true wallet debt by removing the temporary impact of failed recovery credits, and attributing debt introduced by failed SDD top-ups and other wallet movements to payment channels. The solution preserves unmatched movements and makes attribution uncertainty visible.

------------------------------------------------------------------------

## Data Sources

| Challenge | Source table                | Records |
|-----------|-----------------------------|--------:|
| 1         | `c1_wallet_balance_history` |      30 |
| 1         | `c1_recoveries`             |       8 |
| 2         | `c2_wallet_history`         |     143 |
| 2         | `c2_top_ups`                |      38 |
| 2         | `c2_payments`               |      72 |

The two challenges contain separate wallet histories. Results describe the supplied extracts and should not be interpreted as portfolio-wide FinCrime trends.

------------------------------------------------------------------------

## Project Structure

``` text
models/
  staging/
    stg_c1__wallet_balance_history.sql
    stg_c1__recoveries.sql
    stg_c2__wallet_history.sql
    stg_c2__top_ups.sql
    stg_c2__payments.sql
  intermediate/
    int_wallet_balance_history.sql
    int_failed_recovery_windows.sql
    int_true_wallet_balance.sql
    int_failed_top_up_windows.sql
    int_wallet_movements.sql
    int_wallet_debt_episodes.sql
    int_sdd_debt_spending_attribution.sql
    int_non_sdd_debt_attribution.sql
  marts/
    mart_debt_duration.sql
    mart_debt_episode_attribution.sql
analyses/
  satispay_eda.sql
  satispay_data_validation.sql
tests/
  # Singular data quality tests

dbt_project.yml
README.md
.gitignore
```

The tree shows the **logical model organization**, omitting nested folders for brevity. Source and schema YAML files are included in their respective dbt project locations.

------------------------------------------------------------------------

## Key Reporting Metrics

- **True debt duration:** elapsed time in fractional days during which the reconstructed wallet balance remains negative.
- **SDD reversal debt:** incremental negative balance introduced by failed SDD top-up reversals.
- **Other incremental debt:** additional debt introduced by other wallet movements.
- **Gross debt:** opening debt plus all debt increases during an episode, before repayments.
- **Peak debt:** maximum recorded debt during an episode.
- **Closing debt:** outstanding debt at the end of the available history for ongoing episodes; zero for completed episodes.
- **Channel attribution:** estimated SDD debt and directly attributed non-SDD debt across merchant payments, P2P payments, savings deposits, other known channels and unattributed debt.

------------------------------------------------------------------------

## Business Challenge Results

**Challenge 1:** Eight recorded negative balance periods reduce to two true debt episodes after removing failed recovery credits. The longest observed true debt period is **126.18 days**.

**Challenge 2:** Twelve recorded debt episodes were identified, of which eleven were completed and one remained ongoing at the end of the available history.

| Payment channel   | SDD debt (EUR) | Other debt (EUR) | Total (EUR) |
|-------------------|---------------:|-----------------:|------------:|
| Merchant payments |          87.91 |           187.43 |      275.34 |
| P2P payments      |           8.63 |             0.00 |        8.63 |
| Savings deposits  |           7.98 |             0.00 |        7.98 |
| Unattributed      |           2.30 |             0.00 |        2.30 |
| **Total**         |     **106.82** |       **187.43** |  **294.25** |

The outstanding debt at the last observed wallet balance was **EUR 51.00**. Channel amounts are rounded for presentation; SDD attribution is an estimate, not proof of the exact funding source of each payment.

------------------------------------------------------------------------

## Data Quality & Validation

Validation covers:

- Source completeness, transaction identifier uniqueness and wallet history continuity
- Unique recovery credit and reversal matches and valid risk windows
- Preservation of wallet balance grain and consistency of reconstructed balances
- Debt episode boundaries, duration and uniqueness
- Spending allocation limits and overlapping risk windows
- Reconciliation of incremental debt, payment channel attribution and unexplained debt

The previous full `dbt build` completed successfully with **15 models and 121 automated tests** passing, with no warnings, errors or skipped executions. Additional financial validation queries are run separately in BigQuery.

Supporting queries:

- `analyses/satispay_eda.sql`
- `analyses/satispay_data_validation.sql`

------------------------------------------------------------------------

## Running the Project

The project uses dbt Core with the BigQuery adapter. The original environment used Python 3.12, dbt Core 1.12.7 and dbt BigQuery 1.12.4.

1.  Configure a BigQuery connection in a local `profiles.yml` using the `satispay` profile and the EU location.
2.  Load the five supplied source tables into `satispay-takehome.satispay_fincrime_raw`, or update the source definitions for your own BigQuery project and dataset.
3.  Set the target dataset to `satispay_fincrime` to reproduce the original schema names.
4.  Run the following commands from the dbt project directory:

``` bash
dbt debug
dbt build
dbt docs generate
dbt docs serve
```

The EDA and validation files contain standalone BigQuery queries. Run them separately after loading the sources and, where required, building the models. Update their fully qualified table references if using a different environment. Access to the supplied source data and appropriate BigQuery permissions is required.


------------------------------------------------------------------------

## Author

**Nitin Vegi**  
Analytics Engineer
