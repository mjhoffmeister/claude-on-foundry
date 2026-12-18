# Validation

The starter is for evaluation. Configuration checks, Azure access, and a real
Claude Desktop chat verify different things. Record the command, outcome, and
sanitized error for each check; do not retain credentials, IDs, endpoints,
unredacted plan JSON, or chat logs in the starter.

| Layer | What to verify | What it does not prove |
| --- | --- | --- |
| Local | Profile structure, Windows helper path and arguments, egress opt-in, allocation arithmetic, Terraform syntax and provider schemas | Authentication, quota, Marketplace eligibility, or inference |
| Authorized Azure reads | Real CLI credential acquisition under Windows PowerShell 5.1 and CMD, availability/quota, and actual Terraform plan actions for each mode | Model deployment, a usable inference route, or Desktop compatibility |
| Authorized live deployment | New account and child project, selected Claude deployment, read-only reuse of the project, and a bounded streaming Messages request | Desktop chat behavior |
| Desktop | Import/apply and relaunch, preliminary credentials check, and a completed chat against the explicit alias | Enterprise approval or a general support guarantee |

## Guided setup checks

The dated results below describe the workflows actually exercised at the time;
they are not evidence that the newer guided entry points were run live.
Local tests and read-only `-ListOptions` can check the guided interface
without authorizing Azure writes or inference. Existing deployments can use
owner-supplied values without any Azure management calls; discovery instead
requires appropriate read access and validates aliases against the account's
successfully provisioned Claude deployments. The legacy
`Get-FoundryConnection.ps1 -Discover` does not validate those aliases.

A fresh guided run needs a human-operated terminal and separate approval of
Marketplace terms and the reviewed saved plan. Run
`.\tests\Test-FoundryDesktopActivation.ps1` to exercise profile selection and
failure handling against isolated stores with a simulated launch. The guided
commands require Claude Desktop to be fully quit before activation; `-ExportOnly`
leaves the app untouched. `DesktopLaunched` means Windows accepted the launch
request, not that Desktop is ready, inference permission is granted, or a chat
will succeed. Azure deployment and any connection test or inference request
require appropriate authorization; inference can incur charges.

### Existing deployments: Desktop activation smoke test (2026-12-18)

The script-only and Copilot skill routes each started with an empty profile
library, saved and selected an unmanaged Windows Desktop profile, and
dispatched a launch. The two exports matched byte-for-byte, and the model
picker showed Haiku 5.5, Sonnet 5.5, and Opus 5.5. This exercise used an
existing gateway and did not run inference or modify Azure resources.

## Implementation verification: 2026-12-17

| Executed check | Outcome |
| --- | --- |
| `terraform -chdir=infra fmt -check -recursive` | Passed |
| Fresh `terraform -chdir=infra init -backend=false` | Passed; installed AzAPI 2.14.0 and generated a fresh lockfile |
| `terraform -chdir=infra validate -no-color` | Passed |
| `powershell.exe -NoProfile -File .\tests\Test-FoundryProfile.ps1` | Passed |
| `pwsh -NoProfile -File .\tests\Test-FoundryProfile.ps1` | Passed |
| `powershell.exe -NoProfile -File .\tests\Test-FoundryDefaults.ps1` | Passed |
| `pwsh -NoProfile -File .\tests\Test-FoundryDefaults.ps1` | Passed |
| Profile and defaults suites from a separate temporary copy in a path containing spaces, invoked from another directory | Passed; no reference-folder dependency |
| Shipped PS1/CMD helper with the real existing Azure CLI session under Windows PowerShell 5.1, from a different directory and a path with spaces | Passed; token stdout held only in memory, not printed or persisted |
| Real defaults initializer against the selected CLI subscription | Failed with `AuthorizationFailed` for `Microsoft.CognitiveServices/locations/models/read`; no defaults file or Azure changes produced |
| Real read-only readiness script against the selected CLI subscription | Failed with `AuthorizationFailed` for `Microsoft.Resources/subscriptions/providers/read`; no Azure changes |
| Real account discovery | Failed with Azure authorization denial; account/project discovery remains unverified |
| PowerShell parser checks, readiness helper resolution, shipped-file hygiene checks, and relative documentation links | Passed |

Real Terraform mode plans and azd's actual template rendering remain
unverified: no authorized target resource inputs were supplied. A local
Terraform console check exercised equivalent decoded boolean, map, integer,
empty list/object, and optional-string inputs. A provider-free Terraform
plan using the actual variable declarations verified valid bindings and
rejected a new-mode deployment with terms disabled or an empty deployment map;
it was **not** an infrastructure plan. Readiness/catalog/quota/project checks
still need the appropriate Azure permissions and target inputs. No Azure
resource, provider registration, role, or Marketplace agreement was changed.

Those are the initial implementation results. The separately authorized
exercise below tested provisioning and the account-scoped Messages route.

## Authorized Azure exercise: 2026-12-17

| Check | Result |
| --- | --- |
| Azure CLI context, provider registration, and Windows credential helper | Passed in the authorized sandbox |
| Catalog and quota discovery | Reads succeeded. East US 2 listed Azure-hosted Claude Sonnet 5.5 v2, US Data Zone Standard, with a catalog default of 10 capacity units and 167 remaining. Azure omitted minimum and step metadata, so the initializer could not verify an automatic maximum. The exercise used the explicitly approved capacity of 10. |
| New-mode azd preview and provision | Preview showed four creates and no updates or deletions. The dedicated resource group, Foundry account, project, and single deployment were created. Live project parentage and deployment status matched the Terraform output. |
| Reuse and add-only azd previews | Reuse by project name and by full ID showed no managed changes and preserved the account URL and project metadata. Add-only showed one deployment create and no other managed changes. Neither preview was applied. |
| Gateway profile | Generated from the real Terraform output and matched the deployed alias and account URL. |
| Streaming Messages | The first exercise used the Cognitive Services audience and returned **HTTP 401**. It did not establish the cause. Desktop chat was not tested in that exercise. |
| Cleanup | The reviewed destroy plan removed all four test resources. Azure confirmed the dedicated resource group no longer exists. The recoverable soft-deleted account was not purged. Marketplace status and charges were not independently verified. |

Live validation uncovered and verified fixes for two integration defects:
Windows Azure CLI pagination had split ARM URLs at `&`, and Terraform had
rejected existing alias entries without the optional `behavesAs` hint. The
pagination fix passed real reads in both PowerShell editions, and the reuse
previews passed with an alias-only entry.

### Follow-up validation

The replacement environment's deployment succeeded. A token obtained with
`https://ai.azure.com/.default` returned `401 PermissionDenied` while the test
identity had management-plane Owner access. After a separately approved
**Cognitive Services User** assignment on the test account, a bounded request
using the same Foundry scope returned HTTP 200, streamed text, and reached
`message_stop`. The starter now uses that verified scope and still checks the
token's exact audience, tenant, and remaining lifetime. No API key was used.

For the three-model check, the starter generated a separate Gateway + Bearer
profile from existing Haiku 5.5, Sonnet 5.5, and Opus 5.5 deployments on an
authorized Global Standard account. The shipped Messages check completed a
stream for each alias. The user confirmed one successful Claude Desktop chat
with the generated profile; Desktop chats on all three aliases were not
verified. No deployments or role assignments were changed on that account.

After teardown approval, the test-only role assignment and the four managed
sandbox resources were removed. Azure confirmed the sandbox resource group
was gone and the existing deployments still reported `Succeeded`. The
sandbox account was soft-deleted, not purged. Temporary local state and
configuration files were removed without changing the existing suite profile.

After the onboarding improvements, the explicit-capacity initializer was
also run against live read-only catalog and quota data. It preserved the
manually supplied Sonnet selection and reported missing capacity metadata as
unknown. This did not provision a deployment or validate Marketplace
eligibility. The subsequent live exercise is recorded below.

### Fresh-start deployment follow-up: 2026-12-17

The revised `new` path was exercised in a new azd environment with isolated
azd configuration and an explicitly approved Sonnet 5.5 v2, East US 2,
Data Zone Standard, capacity 10 selection. The initializer preserved that
selection. Readiness verified the exact catalog entry, that 10 units fit
observed remaining quota, and that the account subdomain was available.
Capacity bounds and Marketplace
eligibility remained unknown before deployment. An authorized attestation was
submitted with the deployment.

The first Terraform preview rejected the title-case industry value
`Technology`; Terraform accepts only the documented lowercase industry codes.
Readiness now validates this input before planning, the provisioning guide
lists the supported codes, and a negative check confirmed title-case input is
rejected. With the canonical `technology` code, the real preview contained
exactly four creates (resource group, account, project, deployment) and no
updates, deletions, replacements, or role assignments. The exact reviewed
saved plan was applied. All four resources were created, and live reads
confirmed the account, child project, and version 2 deployment succeeded at
capacity 10. The generated profile matched the live connection, and the
token-safe Windows PowerShell credential check passed.

The CLI attempt to grant account-scoped `Cognitive Services User` returned
`PrincipalNotFound`. A later comparison showed that the default CLI directory
lookup and the token for the target tenant had different principal IDs. After
the user confirmed the role was assigned, the shipped streaming Messages
check returned HTTP 200 and reached `message_stop` on the fresh deployment.
A repeat Terraform plan showed no managed changes. Read-only azd reuse
previews by project name and by resource ID both returned the expected
connection with no managed resources. The user confirmed a successful Claude
Desktop chat using the generated profile for the fresh Sonnet deployment.

After teardown authorization, the test-only inference role was removed and
the exact reviewed four-delete Terraform plan was applied. Azure confirmed
that the dedicated resource group was gone and that the previously existing
Haiku, Sonnet, and Opus deployments still reported `Succeeded`. The test
account remains soft-deleted; it was not purged, and Marketplace terms were
not revoked. Test-only local state, plans, logs, and the generated profile
file were removed. The imported Desktop configuration was not removed.

### Clean-copy sharing check

The PowerShell suites passed in both Windows PowerShell 5.1 and PowerShell 7
from a clean copy in a path containing spaces. The copy also passed relative
documentation link checks and Terraform format, fresh provider initialization
with the shipped lockfile, and configuration validation. Share the source
and provider lockfile only, not `.azure`, `.terraform`, state, plans, generated
profiles, local inputs, or logs. `.gitignore` does not exclude files from a
zip of the working directory.

## Local checks

From the starter root, use a fresh provider install, not a cache from another
project:

```powershell
terraform -chdir=infra fmt -check -recursive
terraform -chdir=infra init -backend=false
terraform -chdir=infra validate
powershell.exe -NoProfile -File .\tests\Test-FoundryProfile.ps1
powershell.exe -NoProfile -File .\tests\Test-FoundryDefaults.ps1
```

Repeat the profile checks from a fresh copy under a path with spaces. From a
different working directory, invoke the absolute CMD path under the approved
CLI session. Redirect stdout to `NUL` and record only the exit status and
sanitized stderr; never save the helper output in a file or terminal transcript.
The helper's claims checks are local consistency checks. Foundry verifies the
JWT signature and decides whether data-plane access is allowed.

For plans, target an authorized subscription explicitly, use separate
environments and inspect the real planned actions. `reuse` must have no managed
resource changes; `add-deployments` may create only the requested absent aliases;
`new` must create the resource group, account, required project, and selected
deployments. Existing accounts, projects, and deployments must not be imported,
updated, or recreated. An authorization, provider availability, or plan error
is a result to record, not a reason to run an apply or mock a successful plan.

## Separately authorized live exercise

Implementation approval does not authorize this exercise, Marketplace terms
acceptance, Azure resource creation, or spend. Use an approved sandbox and
obtain authorization for the selected deployment, routing, cost, and terms
before proceeding.

1. Use a fresh azd environment, a dedicated uniquely named test resource group,
   and a dedicated test account. Discover live defaults and review capacity and
   overrides. After authorized terms review, configure the actual attestation
   and terms flag before running readiness, then review the plan showing only
   test-owned resources.
2. With explicit authorization, provision the new account, child project and
   one Claude deployment. Verify project parentage and the connection output.
   If inference RBAC is missing, have the authorized administrator grant
   **Cognitive Services User** or equivalent access on the test account.
3. Generate the profile from the output. Run a small streaming Messages check,
   keeping the token in memory only. Verify the Foundry audience
   (`https://ai.azure.com`), account endpoint, deployment alias, and
   account-scoped inference authorization.

   ```powershell
   .\scripts\Test-FoundryMessages.ps1 -Connection $connection `
     -DeploymentName '<deployment-alias>'
   ```

   This sends a real inference request and may incur charges.

4. In a separate `reuse` environment, select the now-existing project by name
   and by resource ID. Confirm no writes or adoption. Try a distinct alias
   in `add-deployments` only with separate authorization and enough quota.
5. In an authorized Claude Desktop installation, import the profile, apply and
   relaunch, run the preliminary credentials check, then complete a chat.
   Record the Desktop version and sanitized outcome. A green credentials
   check alone is not a pass.
6. Tear down separately owned add-only test deployments first. Before deleting
   the dedicated test account or resource group, compare the live group and
   all account/project descendants with the exact owning environments' state,
   including resources not tracked by Terraform. Verify ownership independently.
   Deleting a parent can cascade to untracked descendants, so a
   Terraform plan alone is not a complete deletion inventory. Stop if anything
   is shared, unaccounted for, inaccessible, or changing concurrently. Never
   delete an existing/shared account, project, or resource group.
   Review the deletion plan, verify deletion and report lingering charges or
   resources. Resource deletion does not revoke Marketplace terms. Remove
   temporary local profiles and plan artifacts.
