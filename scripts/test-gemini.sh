#!/usr/bin/env bash
set -euo pipefail

# Exercise the actual mise tasks without loading tools, local config or credentials.
mise_bin=$(command -v mise)
sandbox=$(mktemp -d)
tmp=$sandbox/consumer
trap 'rm -rf "$sandbox"' EXIT
home=$sandbox/home
external=$home/.config/yororaji/infra-config-private
mkdir -p "$home"
config=$external/google-cloud-terraform/config.toml
mkdir -p "$tmp"/{bin,scripts,.mise,terraform/gemini}
cp scripts/{gemini,check-terraform}.sh scripts/gemini-config.py "$tmp/scripts/"
sed -n '/^\[tasks\./,$p' .mise/config.toml > "$tmp/.mise/config.toml"
sed 's/= ""/= "mock-value"/' .mise/config.local.toml.example > "$tmp/example.toml"
cd "$tmp"
tmp=$(pwd -P)
ln -s "$(command -v python3)" bin/python3
cat >bin/terraform <<'STUB'
#!/usr/bin/env bash
if [[ ${EXPECT_EXTERNAL:-} ]]; then
  set -eu
  [[ $TF_STATE_BUCKET == external-bucket && ! ${TF_SERVICE_ACCOUNT+x} ]]
  if [[ $EXPECT_EXTERNAL == init ]]; then
    [[ ! ${TF_VAR_project_id+x} ]]
  else
    [[ $TF_VAR_project_id == mock-project && $TF_VAR_monthly_budget == 42 ]]
    [[ $TF_VAR_inference_principal == user:caller@example.invalid ]]
    [[ $TF_VAR_billing_account_id == AAAAAA-BBBBBB-CCCCCC ]]
    [[ $TF_VAR_budget_email == alerts@example.invalid ]]
  fi
fi
printf '<%s>' "$@" >>calls
printf '\n' >>calls
if [[ ${FAIL_INIT:-} && $2 == init ]]; then exit 42; fi
STUB
cat >bin/gcloud <<'STUB'
#!/usr/bin/env bash
echo adc >>calls
set -eu
[[ $# == 4 && "$*" == "auth application-default login --impersonate-service-account=$EXPECTED_ACCOUNT" ]]
if [[ ${EXPECT_EXTERNAL:-} ]]; then
  [[ ! ${TF_STATE_BUCKET+x} && ! ${TF_VAR_project_id+x} ]]
fi
STUB
chmod +x bin/terraform bin/gcloud
ln -s terraform bin/tflint
ln -s terraform bin/trivy

run() {
  env -i HOME="$home" PATH="$tmp/bin:/usr/bin:/bin" MISE_OFFLINE=1 \
    MISE_TRUSTED_CONFIG_PATHS="$tmp" "$@"
}

keys=(TF_STATE_BUCKET TF_VAR_project_id TF_VAR_inference_principal TF_VAR_billing_account_id
      TF_VAR_monthly_budget TF_VAR_budget_email)
vars=()
for name in "${keys[@]}"; do vars+=("$name=mock-value"); done

task() {
  : >calls
  run "${vars[@]}" "$mise_bin" run "$@"
}
init='<-chdir=terraform/gemini><init><-input=false><-lockfile=readonly><-backend-config=bucket=mock-value>'
task tfinit
[[ $(cat calls) == "$init" ]]
task gemini:plan -- -no-color '-out=local plan'
[[ $(cat calls) == "$init"$'\n''<-chdir=terraform/gemini><plan><-no-color><-out=local plan>' ]]
task gemini:apply -- -lock-timeout=1m
[[ $(cat calls) == "$init"$'\n''<-chdir=terraform/gemini><apply><-lock-timeout=1m>' ]]

for name in "${keys[@]}"; do
  for action in gemini:plan gemini:apply; do
    : >calls
    if run "${vars[@]}" "$name=" "$mise_bin" run "$action" >log 2>&1; then exit 1; fi
    [[ ! -s calls ]] && grep -q "$name" log || exit 1
    if grep -q mock-value log; then exit 1; fi
  done
done
if run "$mise_bin" run tfinit >log 2>&1; then exit 1; fi
[[ ! -s calls ]] && grep -q TF_STATE_BUCKET log || exit 1
for arg in -auto-approve tfplan; do
  if task gemini:apply -- "$arg" >log 2>&1; then exit 1; fi
  [[ ! -s calls ]]
done
if run "${vars[@]}" TF_CLI_ARGS_apply=-auto-approve "$mise_bin" run gemini:apply >log 2>&1; then exit 1; fi
[[ ! -s calls ]]
if run "${vars[@]}" FAIL_INIT=1 "$mise_bin" run gemini:apply >log 2>&1; then exit 1; fi
[[ $(cat calls) == "$init" ]]
: >calls
mkdir -p "$external/google-cloud-terraform"
echo '[bad' >"$config"
run "$mise_bin" run tfcheck
grep -q '<init><-backend=false>' calls
if grep -q 'backend-config' calls; then exit 1; fi

cat >"$config" <<'TOML'
[env]
TF_STATE_BUCKET = "external-bucket"
TF_SERVICE_ACCOUNT = "admin@mock-project.iam.gserviceaccount.com"
TF_VAR_project_id = "mock-project"
TF_VAR_inference_principal = "user:caller@example.invalid"
TF_VAR_billing_account_id = "AAAAAA-BBBBBB-CCCCCC"
TF_VAR_monthly_budget = 42
TF_VAR_budget_email = "alerts@example.invalid"
TOML
cp "$config" valid.toml

selected() {
  : >calls
  run EXPECT_EXTERNAL="$1" \
    EXPECTED_ACCOUNT=admin@mock-project.iam.gserviceaccount.com "$mise_bin" run "$2" "${@:3}"
}
reject() {
  : >calls
  if run "$mise_bin" run "$@" >log 2>&1; then exit 1; fi
  [[ ! -s calls ]]
  if grep -Eq 'mock-value|external-bucket|example.invalid|mock-project' log; then exit 1; fi
}

# Start clean, then keep the conflicting legacy file in place until rollback.
selected plan gemini:plan
mv example.toml .mise/config.local.toml
selected adc gemini:adc
[[ $(cat calls) == adc ]]
selected plan gemini:plan -- -no-color
external_init=${init/mock-value/external-bucket}
[[ $(cat calls) == "$external_init"$'\n''<-chdir=terraform/gemini><plan><-no-color>' ]]
selected apply gemini:apply -- -parallelism=2
[[ $(cat calls) == "$external_init"$'\n''<-chdir=terraform/gemini><apply><-parallelism=2>' ]]
reject gemini:apply -- -auto-approve
reject gemini:apply -- tfplan
chmod 000 "$config"
if [[ ! -r $config ]]; then reject tfinit; fi
chmod 600 "$config"
mv "$config" "$config.saved"
ln -s missing "$config"
reject tfinit
mv "$config" "$config.broken"
ln -s "$tmp/valid.toml" "$config"
reject gemini:plan
mv "$config" "$config.outside"
mkdir "$config"
reject gemini:adc
rmdir "$config"
mv "$config.saved" "$config"

head -2 valid.toml >"$config"
selected init tfinit
[[ $(cat calls) == "$external_init" ]]
reject gemini:plan
reject gemini:adc
sed -n '1p;3p' valid.toml >"$config"
selected adc gemini:adc
reject tfinit
for bad in true 0 1.5 '"42"'; do
  sed "s/= 42/= $bad/" valid.toml >"$config"
  reject gemini:apply
done
for extra in 'TF_STATE_BUCKET = "other"' 'TF_CLI_ARGS_apply = "-auto-approve"' '[bad'; do
  { cat valid.toml; echo "$extra"; } >"$config"
  reject gemini:plan
done
# Moving only the per-repository file restores the legacy source.
mv "$config" "$config.saved"
run EXPECTED_ACCOUNT=mock-value "$mise_bin" run gemini:adc
: >calls
run "$mise_bin" run gemini:plan
[[ $(cat calls) == "$init"$'\n''<-chdir=terraform/gemini><plan>' ]]
echo 'Gemini mise task stub tests passed.'
