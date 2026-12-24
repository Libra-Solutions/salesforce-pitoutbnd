# salesforce-pitoutbnd – Salesforce DX project

Source for the PIT Outbound sandbox (`https://oasiscrm--pitoutbnd.sandbox.my.salesforce.com/`). Repo: `Libra-Solutions/salesforce-pitoutbnd`.

## Layout
- Source: `force-app/main/default` (single package directory); manifest in `manifest/package.xml`
- API version: see `sfdx-project.json`

## Org alias (local machine)
- This repo deploys to the `pitoutbnd` sf alias = `https://oasiscrm--pitoutbnd.sandbox.my.salesforce.com` (verified with `sf org display --target-org pitoutbnd`).
- Always pass `--target-org pitoutbnd` explicitly; do not rely on the default org.
- There is no production alias in this workflow. Never deploy to production.

## Commands
- CI uses `.forceignore` for both delta manifest generation and Salesforce source packaging. Keep org-managed integration settings excluded from both.
- To deploy without Apex tests while keeping sandbox Deliverability at **System email only**, use **Actions > Deploy to sandbox > Run workflow** on `main` and select **Skip all Apex tests for this sandbox deployment (NoTestRun)**. Leave `from_sha` blank after the first successful deployment. This one-run override does not change Salesforce settings, automatic deploys, or PR validation.
- Validate (nothing saved): `sf project deploy start --dry-run --source-dir force-app --test-level RunLocalTests --target-org pitoutbnd`
- Tests: `sf apex run test --test-level RunLocalTests --target-org pitoutbnd --wait 20 --result-format human`
- Retrieve: `sf project retrieve start --source-dir <path> --target-org pitoutbnd`
