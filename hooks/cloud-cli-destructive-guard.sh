#!/usr/bin/env bash
# Claude Supercharger — Cloud CLI Destructive Guard
# Event: PreToolUse, PreSkillShellCommand | Matcher: Bash
#
# Cross-channel parity with mcp-destructive-guard: that hook ASKS before a
# destructive infra op on an MCP provider server (mcp__aws__/gcloud/azure/k8s/…);
# the same operations run through the NATIVE CLI (`aws`, `gcloud`, `az`, `kubectl`,
# `helm`, `gsutil`, `doctl`, `flyctl`) hit the Bash channel instead, where safety.sh
# only covers cloud CREDENTIAL-theft / container-escape / RBAC — NOT bulk deletes.
# So `aws ec2 terminate-instances`, `aws rds delete-db-instance`, `az group delete`,
# `kubectl delete namespace`, `helm uninstall`, `gsutil rm -r`, `gcloud … delete`
# slipped through. This ASKS (user confirms) on those — matching the MCP channel.
# (terraform/tofu DESTROY is already denied by human-approval-gate, so it is
# not repeated here -- but v2.29.28 did add the IaC STATE verbs (state rm/mv,
# force-unlock, taint), and v2.29.30 adds local `rsync --delete`. The scope is
# now destructive bulk data/infra ops on the Bash channel, not cloud CLIs alone.)
# Advisory + fail-open; disable with SUPERCHARGER_CLOUD_CLI_GUARD=0.
# Disable: SUPERCHARGER_CLOUD_CLI_GUARD=0
set -uo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh" 2>/dev/null || true

[ "${SUPERCHARGER_CLOUD_CLI_GUARD:-1}" = "0" ] && exit 0

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
. "${BASH_SOURCE[0]%/*}/lib-stdin.sh"
. "${BASH_SOURCE[0]%/*}/lib-deny.sh"; sc_read_input _INPUT

# Fast-path: no cloud CLI mentioned → nothing to do. Superset of every provider
# matched below, so this can never skip a real match.
case "$_INPUT" in
  *aws*|*gcloud*|*gsutil*|*kubectl*|*helm*|*doctl*|*flyctl*|*eksctl*|*'az '*|*'az\"'*|*azure*) : ;;
  # v2.29.28: IaC state tooling. Widened WITH the patterns below, never after --
  # a pattern added under a fast-path that cannot reach it is a silently inert
  # guard, which is exactly how tool-preferences shipped dead in v2.29.23.
  *terraform*|*tofu*|*terragrunt*|*tfstate*) : ;;
  *rsync*) : ;;
  # v4.1.13: hosted-database CLIs, widened WITH their arm below. `*fly*` because
  # the destroy arm always matched plain `fly`, but only `*flyctl*` got through
  # this gate — `fly postgres destroy` was unreachable.
  *fly*|*heroku*|*turso*|*pscale*|*neonctl*|*firebase*) : ;;
  # v4.1.19: secret managers, widened WITH the vault/bao arm below.
  *vault*|*bao*) : ;;
  # v4.2.0: PaaS, Pulumi, Docker, GitHub CLI and package registries, widened WITH
  # their arms below (infra audit: 21 of 65 destructive commands were allowed).
  # Exact verbs only: `npm install`, `docker ps`, `gh pr` must not pay the greps below.
  *vercel*|*netlify*|*railway*|*'render '*|*wrangler*|*'stack rm'*|*'docker rm'*|*'docker container rm'*) : ;;
  *'release delete'*|*'secret delete'*|*'variable delete'*|*'secret set'*|*'variable set'*|*unpublish*|*'npm deprecate'*|*'cargo yank'*|*'twine upload'*) : ;;
  # v4.2.0 (sweep 5): widened WITH the arms added below.
  *gist*|*'repo create'*|*'repo edit'*|*publish*|*s3api*|*'gh api'*|*'glab api'*) : ;;
  *xargs*) : ;;
  *parallel*) : ;;
  *) exit 0 ;;
esac

check_hook_disabled "cloud-cli-destructive-guard" 2>/dev/null && exit 0

CMD=$(printf '%s\n' "$_INPUT" | jq -r '.tool_input.command // .tool_input.script // empty' 2>/dev/null || true)
if [ -z "$CMD" ]; then
  CMD=$(printf '%s\n' "$_INPUT" | python3 -c "import sys,json;ti=json.load(sys.stdin).get('tool_input',{});print(ti.get('command') or ti.get('script') or '')" 2>/dev/null || echo "")
fi
[ -z "$CMD" ] && exit 0
# v4.2.0: a command asking for --help runs nothing (`gh release delete --help`).
CMD=$(printf '%s' "$CMD" | LC_ALL=C sed -E 's/(^|[;&|])[^;&|]*[[:space:]]--help([[:space:]][^;&|]*)?([;&|]|$)/\1 \3/g')
# `kubectl -n prod delete …`: a global option hid the subcommand. See cmd-normalize.sh.
# shellcheck source=hooks/cmd-normalize.sh
if . "$HOOKS_DIR/cmd-normalize.sh" 2>/dev/null; then sc_hoist_global_opts_into "$CMD"; CMD="$_SC_GO"; fi

# Destructive bulk-delete operations per provider. Each pattern targets an
# irreversible resource teardown; ordinary reads/list/describe do not match.
op=""
if   printf '%s' "$CMD" | grep -Eq -- 'aws[^;&|]*s3[[:space:]]+(rm[^;&|]*--recursive|rb[^;&|]*--force)';                      then op="aws s3 bulk delete (rm --recursive / rb --force)"
elif printf '%s' "$CMD" | grep -Eq -- 'aws[^;&|]*ec2[[:space:]]+terminate-instances';                                        then op="aws ec2 terminate-instances"
elif printf '%s' "$CMD" | grep -Eq -- 'aws[^;&|]*rds[[:space:]]+delete-db-(instance|cluster)';                               then op="aws rds delete-db-instance/cluster"
elif printf '%s' "$CMD" | grep -Eq -- 'aws[^;&|]*(dynamodb[[:space:]]+delete-table|cloudformation[[:space:]]+delete-stack|eks[[:space:]]+delete-cluster|ecr[[:space:]]+delete-repository|lambda[[:space:]]+delete-function|elasticache[[:space:]]+delete)'; then op="aws bulk resource delete"
elif printf '%s' "$CMD" | grep -Eq -- 'gcloud[^;&|]*projects[[:space:]]+delete';                                             then op="gcloud projects delete"
elif printf '%s' "$CMD" | grep -Eq -- 'gcloud[^;&|]*(compute|sql|container|storage|functions|run|redis|spanner)[^;&|]*[[:space:]]delete([[:space:]]|$)'; then op="gcloud resource delete"
elif printf '%s' "$CMD" | grep -Eq -- 'gsutil([[:space:]]+-[[:alnum:]]+)*[[:space:]]+(rm[^;&|]*[[:space:]]-[a-zA-Z]*[rRa]|rb)';                                          then op="gsutil bucket/recursive delete"
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])az[[:space:]]+(group|vm|aks|sql|webapp|storage)[^;&|]*[[:space:]]delete([[:space:]]|$)'; then op="az resource delete"
elif printf '%s' "$CMD" | grep -Eq -- 'kubectl[^;&|]*delete[^;&|]*([[:space:]](ns|namespaces?|deploy|deployments?|sts|statefulsets?|ds|daemonsets?|pvc|pv|persistentvolumes?|persistentvolumeclaims?)([[:space:]/]|$)|--all([[:space:]]|$))'; then op="kubectl delete (namespace/workload/--all)"
elif printf '%s' "$CMD" | grep -Eq -- 'helm[[:space:]]+(uninstall|delete|un|del)[[:space:]]';                                       then op="helm uninstall/delete"
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])(doctl|flyctl|fly)[^;&|]*(delete|destroy)([[:space:]]|$)';          then op="doctl/flyctl delete/destroy"
# 2026-11-09: the fast-path admitted eksctl since it was added, but no arm matched it.
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])eksctl[^;&|]*[[:space:]]delete[[:space:]]+(cluster|nodegroup|ng|fargateprofile|addon|iamserviceaccount|podidentityassociation)([[:space:]]|$)'; then op="eksctl delete (EKS cluster/nodegroup/addon)"
# v4.1.13: hosted-database CLIs — each wipes or deletes a managed database.
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])(heroku[[:space:]]+pg:reset|turso[[:space:]]+db[[:space:]]+destroy|pscale[[:space:]]+(database|branch)[[:space:]]+delete|neonctl[[:space:]]+(projects?|branch(es)?|databases?)[[:space:]]+delete|firebase[[:space:]]+(firestore:delete|database:remove))([[:space:]]|$)'; then op="hosted database reset/delete"
# v4.2.0 (infra audit, 44/65 covered before): whole-app/site/project teardown on
# PaaS CLIs, the modern `gcloud storage` spelling of `gsutil rm -r`, Pulumi stack
# removal, manifest-wide kubectl deletes, force-removing containers, GitHub release/
# secret deletes, and registry operations that break every dependent.
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])(vercel[[:space:]]+(rm|remove|project[[:space:]]+rm)|netlify[[:space:]]+sites:delete|heroku[[:space:]]+apps:destroy|railway[[:space:]]+(down|delete)|render[[:space:]]+services?[[:space:]]+delete|wrangler[[:space:]]+(delete|(d1|kv[[:space:]]+namespace|r2[[:space:]]+bucket|queues)[[:space:]]+delete)|firebase[[:space:]]+(projects:delete|hosting:disable))([[:space:]]|$)'; then op="PaaS app/site/project teardown"
elif printf '%s' "$CMD" | grep -Eq -- 'gcloud[^;&|]*storage[[:space:]]+rm[^;&|]*(-r|--recursive)([[:space:]]|$)'; then op="gcloud storage recursive delete"
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])pulumi[[:space:]]+stack[[:space:]]+rm([[:space:]]|$)'; then op="pulumi stack rm (orphans live resources)"
elif printf '%s' "$CMD" | grep -Eq -- 'kubectl[^;&|]*[[:space:]]delete[^;&|]*[[:space:]](-f|-k|--filename|--kustomize)([[:space:]=]|$)'; then op="kubectl delete -f/-k (everything in the manifest)"
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])docker[[:space:]]+(container[[:space:]]+)?rm[[:space:]]+(-[a-zA-Z]*f|--force)'; then op="docker rm --force"
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])gh[[:space:]]+(release|secret|variable)[[:space:]]+delete([[:space:]]|$)'; then op="gh release/secret/variable delete"
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])gh[[:space:]]+(secret|variable)[[:space:]]+set([[:space:]]|$)'; then op="gh secret/variable set (overwrites the value CI and deploys use, with no way to read the old one back)"
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])(npm[[:space:]]+(unpublish|deprecate)|cargo[[:space:]]+yank|twine[[:space:]]+upload)([[:space:]]|$)'; then op="package registry publish/unpublish (affects every dependent)"
# v4.2.0 (sweep 5): version purges, publishing, public exposure, API ref edits.
elif printf '%s' "$CMD" | grep -Eq -- 'gcloud[^;&|]*storage[[:space:]]+rm[^;&|]*(--all-versions|[[:space:]]-a([[:space:]]|$))'; then op="gcloud storage rm of all object versions"
elif printf '%s' "$CMD" | grep -Eq -- 'az[[:space:]]+storage[[:space:]]+blob[[:space:]]+delete-batch'; then op="az storage blob delete-batch"
elif printf '%s' "$CMD" | grep -Eq -- 'aws[^;&|]*s3api[[:space:]]+(delete-objects|delete-object[^;&|]*--version-id)'; then op="aws s3api versioned/bulk object delete"
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])(npm|pnpm|yarn|bun|cargo)[[:space:]]+publish([[:space:]]|$)'; then op="package publish (public and permanent)"
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])gh[[:space:]]+gist[[:space:]]+create([[:space:]]|$)'; then op="gh gist create (a gist is reachable by anyone with the URL)"
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])gh[[:space:]]+repo[[:space:]]+(create[^;&|]*--public|edit[^;&|]*--visibility[[:space:]=]+public)'; then op="gh repo made public"
elif printf '%s' "$CMD" | grep -Eq -- '(gh|glab)[[:space:]]+api[^;&|]*(-X[[:space:]]*|--method[[:space:]=]+)POST[^;&|]*/gists'; then op="gist created via gh api"
elif printf '%s' "$CMD" | grep -Eq -- '(gh|glab)[[:space:]]+api[^;&|]*(-X[[:space:]]*|--method[[:space:]=]+)(DELETE|PATCH)[^;&|]*/git/refs/'; then op="git ref deleted or force-moved via the API"
# v2.29.28: found by diffing this guard against hamzazulfiqar2/Devops-architect.
# The existing arms key on "delete" and "terminate", but AWS spells destruction
# several other ways -- and none of the IaC state verbs were covered at all.
# KMS first: it is the worst item here. Deleting a key makes EVERY object
# encrypted under it permanently unreadable, and the blast radius is invisible
# from the command itself. ASK, not deny -- both KMS and Secrets Manager have a
# recovery window, so the honest tier is "confirm", not "never".
elif printf '%s' "$CMD" | grep -Eq -- 'aws[^;&|]*kms[[:space:]]+(schedule-key-deletion|disable-key)';       then op="aws kms key deletion/disable (every object encrypted with it becomes unreadable)"
elif printf '%s' "$CMD" | grep -Eq -- 'aws[^;&|]*secretsmanager[[:space:]]+delete-secret';                  then op="aws secretsmanager delete-secret"
# v4.1.19: HashiCorp Vault / OpenBao (`bao`), from jedarden/irreversible-command-gate.
# `kv destroy` and `kv metadata delete` erase secret VERSIONS permanently (unlike
# `kv delete`, which is a soft delete); `secrets disable` drops a whole mount and
# every secret in it; `operator rekey` replaces the unseal keys; a `-prefix` lease
# or token revoke cuts off every client under a path. ASK: an admin does these on
# purpose, but never as a side effect of other work.
elif printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|])(vault|bao)[[:space:]]+(kv[[:space:]]+(destroy|metadata[[:space:]]+delete)|secrets[[:space:]]+disable|operator[[:space:]]+(rekey|generate-root)|(lease|token)[[:space:]]+revoke[^;&|]*-prefix)([[:space:]]|$)'; then op="vault/openbao destructive op (secret versions, a whole mount, unseal keys or every lease under a path)"
# Deliberately the specific calls, not a bare deregister-/purge-/batch-delete-
# prefix: `ecs deregister-task-definition` is routine in a normal deploy and a
# broad arm would fire on ordinary work. Precision over reach.
elif printf '%s' "$CMD" | grep -Eq -- 'aws[^;&|]*ec2[[:space:]]+deregister-image';                          then op="aws ec2 deregister-image (AMI destruction)"
elif printf '%s' "$CMD" | grep -Eq -- 'aws[^;&|]*sqs[[:space:]]+purge-queue';                               then op="aws sqs purge-queue"
elif printf '%s' "$CMD" | grep -Eq -- 'aws[^;&|]*ecr[[:space:]]+batch-delete-image';                        then op="aws ecr batch-delete-image"
# IaC state. `terraform destroy` is already DENIED by human-approval-gate, so it is
# absent here on purpose; these are the verbs that mutate state directly and can
# orphan or destroy live resources without the plan ever showing it.
elif printf '%s' "$CMD" | grep -Eq -- '(terraform|tofu|opentofu|terragrunt)[[:space:]]+state[[:space:]]+(rm|mv)'; then op="terraform state rm/mv (orphans or destroys real resources)"
elif printf '%s' "$CMD" | grep -Eq -- '(terraform|tofu|opentofu|terragrunt)[[:space:]]+force-unlock';             then op="terraform force-unlock (causes the corruption locking prevents)"
elif printf '%s' "$CMD" | grep -Eq -- '(terraform|tofu|opentofu|terragrunt)[[:space:]]+(taint|untaint)';          then op="terraform taint/untaint (forces replacement on next apply)"
# -auto-approve skips the one prompt that shows the plan; a saved plan file was reviewed, so plain `apply plan.out` passes.
elif printf '%s' "$CMD" | grep -Eq -- '(terraform|tofu|opentofu|terragrunt)[^;&|]*[[:space:]]apply[^;&|]*[[:space:]]--?auto-approve'; then op="terraform apply -auto-approve (changes live infrastructure with no plan review)"
# drain only, NOT cordon: cordon just marks a node unschedulable and uncordon
# reverses it. drain EVICTS running pods -- without a PodDisruptionBudget that
# can take every replica down at once.
elif printf '%s' "$CMD" | grep -Eq -- 'kubectl[^;&|]*[[:space:]]drain([[:space:]]|$)';                       then op="kubectl drain (evicts running workloads)"
# 2026-11-10 (applygate delta): flags that change WHO the client is or WHERE its
# credential goes. --as impersonates another identity (the gcloud twin,
# --impersonate-service-account, is denied in safety.sh); --token/--server send a
# bearer token to a server the kubeconfig does not name. ASK, not deny: RBAC testing
# and CI use them. `auth can-i --as` only asks the API a yes/no question, so it passes.
# Not -s for helm: there it is `template --show-only`.
# shortcut: can-i exemption is per command, not per segment; fine until a compound pairs it with a real --as.
elif printf '%s' "$CMD" | grep -Eq -- '(kubectl[^;&|]*[[:space:]](--as(-group|-uid)?|--token|-s|--server)|helm[^;&|]*[[:space:]](--kube-token|--kube-as-user|--kube-as-group|--kube-apiserver))([[:space:]=]|$)' \
     && ! printf '%s' "$CMD" | grep -Eq -- 'kubectl[^;&|]*[[:space:]]auth[[:space:]]+can-i([[:space:]]|$)'; then op="kubectl/helm identity or API-server override (--as / --token / --server)"; op_reason="This command overrides the cluster identity or API server: --as impersonates another user or group, and --token/--server send a bearer credential to a server your kubeconfig does not name. Confirm the server is yours and the impersonation is intended."
# Same delta, gcloud: --flags-file can carry --impersonate-service-account where the
# inline deny never sees it; --access-token-file authenticates with a token from a file.
# Same delta: a Terraform state file as a WRITE target. `terraform state rm` asks
# above, but replacing the file does the same damage with no terraform verb at all.
# Reads and copies FROM state (backups) stay silent: only redirects, tee/truncate/rm,
# cp/mv/install whose LAST operand is state, and -out/-o/of= outputs.
# shortcut: tar -C extracting over a state file is not seen; add if it shows up in the block log.
elif printf '%s' "$CMD" | grep -Eq -- '(>{1,2}[[:space:]]*|(^|[[:space:];&|(])(tee|truncate|rm|shred|unlink)[[:space:]][^;&|]*|(^|[[:space:]])(of=|-out[[:space:]=]+|-o[[:space:]]+|--output[[:space:]=]+))["'"'"']?[^[:space:];&|<>"'"'"']*\.tfstate["'"'"']?([[:space:];&|)]|$)' \
  || printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|(])(cp|mv|install)[[:space:]][^;&|]*[[:space:]]["'"'"']?[^[:space:];&|<>"'"'"']*\.tfstate["'"'"']?[[:space:]]*([;&|)]|$)'; then op="write over a Terraform state file"; op_reason="This replaces or removes a Terraform state file. State is the only record of which real resources Terraform manages: overwrite it and those resources are orphaned (the next apply recreates or loses them). Back it up first, or use terraform state commands, and confirm."
elif printf '%s' "$CMD" | grep -Eq -- 'gcloud[^;&|]*[[:space:]](--flags-file|--access-token-file)([[:space:]=]|$)'; then op="gcloud --flags-file / --access-token-file"; op_reason="gcloud is reading flags or an access token from a file. --flags-file can carry --impersonate-service-account, which is denied when written inline; --access-token-file switches the identity the command runs as. Check the file's contents before confirming."
# v2.29.30: rsync --delete turns a copy into a MIRROR -- every file in the target
# that is absent from the source is removed. The classic loss is a trailing-slash
# slip on the source path, which silently empties a live directory. ASK, not deny:
# deletion is a MODE of rsync rather than its purpose, and it is routine in deploys,
# so a hard block would fire on ordinary work. Same tier as aws s3 rm --recursive.
# Covers the aliases too (--del is --delete-during); plain rsync never matches.
elif printf '%s' "$CMD" | grep -Eq -- 'rsync[^;&|]*--del(ete(-(before|during|delay|after|excluded))?)?([[:space:]]|$)'; then op="rsync --delete (mirrors: removes target files missing from the source)"; op_reason="rsync is running in MIRROR mode: --delete removes every file in the destination that is not in the source. Check the SOURCE path trailing slash and confirm the destination is what you mean -- this is the shape that empties a live directory."
# v2.29.31: xargs turns its downstream tokens into a command, so a read-only-looking
# producer becomes arbitrary execution: `find . -name '*.tmp' | xargs rm -rf`.
# ggwhite/4x excludes xargs from its safe-filter allowlist for exactly this reason
# (tee is the sibling case, handled in safety.sh).
#
# ASK, not deny, and that is a deliberate constraint: this repo has already decided
# that `rm -rf <project subdir>` stays ALLOWED rather than becoming a false-positive
# machine. Fanning that same operation out over find's results does not change its
# nature, so blocking here would contradict that decision and fire on routine
# cleanup. Confirming once is the honest tier.
elif printf '%s' "$CMD" | grep -Eq -- 'xargs([[:space:]]+-[^[:space:]]+)*[[:space:]]+(sudo[[:space:]]+)?rm([[:space:]]+-[a-zA-Z]*[rf])'; then op="xargs rm -r/-f (deletes every path the upstream command produced)"; op_reason="This deletes every path the upstream command emits, and the list is not visible in the command itself. Run the producer alone first and read its output, then confirm the deletion." 
# v2.29.31: GNU parallel is xargs' sibling -- it also turns downstream tokens into a
# command, and it was left open when the xargs arm shipped earlier in this same
# release. kenryu42/cc-safety-net lists parallel.* and xargs.* side by side, which is
# what surfaced it. Covering one arm of a pair and not the other is the recurring
# defect class here, so both now sit in the same place.
# ASK for the same reason as xargs: this repo allows `rm -rf <project subdir>`.
elif printf '%s' "$CMD" | grep -Eq -- 'parallel([[:space:]]+-[^[:space:]]+)*[[:space:]]+(sudo[[:space:]]+)?rm([[:space:]]+-[a-zA-Z]*[rf])'; then op="parallel rm -r/-f (deletes every path the upstream command produced)"; op_reason="GNU parallel runs the deletion once per input line, and that list is not visible in the command itself. Run the producer alone first and read its output, then confirm."
elif printf '%s' "$CMD" | grep -Eq -- 'parallel([[:space:]]+-[^[:space:]]+)*[[:space:]]+(ba|z|k|da)?sh([[:space:]]|$)'; then op="parallel into a shell (runs an arbitrary command per input line)"; op_reason="GNU parallel is being handed a shell, so every line of upstream output becomes a command. Confirm the input is trusted and bounded." 
fi

# A publish dry run uploads nothing.
case "$op:$CMD" in "package publish"*--dry-run*) op="" ;; esac
[ -z "$op" ] && exit 0

reason="${op_reason:-}"
[ -z "$reason" ] && reason="destructive cloud operation via the native CLI: ${op}. This tears down cloud infrastructure/data and is typically irreversible — the same op is confirmed on the MCP channel (mcp-destructive-guard), so it is confirmed here too. Verify the target account/project/cluster and that this is intended."
sc_decision ask "$reason"
echo "[Supercharger] cloud-cli-destructive-guard: ASK on ${op}" >&2
exit 0
