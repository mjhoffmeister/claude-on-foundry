# Troubleshooting

Start in the starter root in Windows PowerShell 5.1. The existing-account
quickstart in the [README](../README.md) shows a token-safe helper check and
optional read-only account/deployment discovery. Do not paste credentials,
run the raw helper in a terminal, enable CLI debug logging, or share
unredacted diagnostics.

| Symptom | Check |
| --- | --- |
| Script or helper file not found | Keep the downloaded starter folder together, set the current directory to its root, and confirm the paths with `Test-Path`. Generated profiles contain an absolute CMD path: regenerate after moving the folder or changing machines or Windows users. |
| Script execution is blocked | Check `Get-ExecutionPolicy -List` and your organization's application policy. Ask an administrator for the approved way to run the scripts; don't use an execution-policy bypass. |
| Helper exits nonzero, no token | Confirm `az` is visible to Windows PowerShell 5.1 and to Desktop's process, the tenant matches the profile, and the same Windows user has an approved CLI session. Renew it in a separate terminal with your organization's approved sign-in. Don't change execution policy or work around device policy. |
| Helper works but Foundry returns HTTP 401 | Check the actual account URL, tenant and Bearer scheme. The helper requests `https://ai.azure.com/.default` and requires the `https://ai.azure.com` token audience, as documented in [Microsoft's Claude guide](https://learn.microsoft.com/azure/foundry/foundry-models/how-to/use-foundry-models-claude). A `401 PermissionDenied` can also indicate missing data-plane permission; a successful helper check is not proof of that permission. |
| `PermissionDenied` or HTTP 403 | Ask the administrator to verify account-scoped **Cognitive Services User** (the least-privilege built-in role for keyless Claude model invocation) or **Foundry User** (the Foundry-native alternative) for the identity and tenant used by the helper. The observed Claude Messages data action is `Microsoft.CognitiveServices/accounts/AIServices/providers/action`. **Foundry Agent Consumer** applies to agent endpoints, not this direct `/anthropic/v1/messages` call. A custom role could restrict access to the required data action, but an administrator must validate and test that definition. Management roles such as Owner or Contributor alone do not establish this data-plane permission. Check inheritance, group membership, deny assignments and propagation with the administrator; renew the approved CLI session if needed. The starter does not assign roles. See Microsoft's [Claude invocation role guidance](https://learn.microsoft.com/azure/developer/ai/how-to/deploy-claude-foundry#customize-the-deployment), [Claude Code RBAC guidance](https://learn.microsoft.com/azure/foundry/foundry-models/how-to/configure-claude-code#configure-azure-rbac), and [Foundry built-in role definitions](https://learn.microsoft.com/azure/foundry/concepts/rbac-foundry#built-in-roles). |
| Account or deployment discovery returns `AuthorizationFailed` | The optional CLI commands need management-plane read access to that account and its deployments. Ask the owner for the endpoint and aliases directly, or request appropriate read permissions; inference-only access can still use the direct profile flow. Discovery access alone does not grant inference. |
| Guided discovery lists no deployment or rejects an alias | Verify the selected account and exact deployed alias, read permissions, model and successful provisioning status. Discovery only offers successfully provisioned Anthropic Claude deployments. Ask the owner for the correct endpoint and alias if management reads are unavailable; do not treat the legacy `Get-FoundryConnection.ps1 -Discover` as live alias validation. |
| Guided setup needs a terminal or reports missing inputs | `-NonInteractive` fails rather than prompting for missing values. Supply the required non-secret values or run interactively. Fresh provisioning requires a real human-operated terminal for separate terms and plan approvals; an agent must not answer them. Read-only `-ListOptions` does not require an interactive terminal. |
| Desktop activation preflight fails | The default guided flows require Claude Desktop to be fully closed and unmanaged before profile activation. Close every Claude Desktop process and retry. If policy-managed settings block activation, use `-ExportOnly` to generate the profile without activation and coordinate with your administrator. |
| Desktop activation fails after deployment succeeded | Do not redeploy. Check whether Desktop already selected the profile, since an unconfirmed launch can leave it applied. If it was not installed, follow [activation recovery](provisioning.md#recover-the-profile-without-redeploying) with the existing JSON and trusted helper. |
| Fresh deployment succeeded but profile generation failed | Preserve the owning azd environment and state; use [output-only recovery](provisioning.md#recover-the-profile-without-redeploying) instead of redeploying. If ownership or state is uncertain, stop. The profile generator refuses to overwrite an existing file. |
| Capacity, quota or Marketplace eligibility is unknown | Independently verify the exact selection and missing rules with an authorized source or administrator. Do not treat unknown as approval or override a confirmed unavailable choice or quota shortfall. |
| Assigning the inference role returns `PrincipalNotFound` | Select the user's Entra object in the tenant that owns the Foundry account. A CLI lookup in a different tenant can return a different object ID for the same email address. Verify the grant in the target account's IAM; don't assign a broader role or scope to work around the error. |
| HTTP 404 | Verify the actual account custom subdomain and explicit deployment alias. The base URL ends in `/anthropic`, not `/v1/messages`, and is account-scoped even when you selected a project. A catalog model name is not necessarily a deployment alias. |
| HTTP 429 or deployment capacity error | Verify the SKU's pool, requested capacity, current usage, and regional availability. Inference throttling and deployment quota are separate; an allocation does not guarantee immediate service capacity. |
| DNS, timeout, or private endpoint restriction | Check connectivity from the machine that runs Desktop and the helper, including required private DNS and authorized network paths. Cowork host allowlists do not change Windows network access or Foundry networking. Do not disable TLS or open an existing account to work around policy. |
| Deployment or readiness fails before inference | Check the selected subscription and tenant, provider registration, model/version/SKU eligibility, and Marketplace agreement status. Ask the administrator to confirm anything the API couldn't establish. The starter does not register providers, request quota, or grant permission. Terms acceptance is not a remedy for a missing role or unavailable capacity. |

In one authorized exercise, the correct Foundry-scoped token with management
Owner access received **401 PermissionDenied**. After a separately approved
account-scoped Cognitive Services User assignment, the same scope completed a
streaming request. This is evidence for that environment, not proof that every
401 has the same cause or that a role assignment guarantees access.

In the reference setup, an affected Claude Desktop **Foundry-provider** build
could pass the credential probe because the probe honored helper headers, while
real chat used a different, API-key-oriented path. That was a build-specific
observation, not a claim about all Desktop versions. This starter uses only
**Gateway + Bearer**. Even on that path, the probe is preliminary; use a new
chat against the explicit alias to verify the real route. See
[Validation](validation.md).
