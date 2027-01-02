#!/usr/bin/env bash
set -euo pipefail

action=$1
shift
root=terraform/gemini

require_env() {
  local name
  for name in "$@"; do
    if [[ -z ${!name:-} ]]; then
      printf '環境変数 %s を設定してください。\n' "$name" >&2
      exit 1
    fi
  done
}

if [[ $action == adc ]]; then
  (( $# == 0 )) || exit 1
  require_env TF_SERVICE_ACCOUNT
  exec gcloud auth application-default login --impersonate-service-account="$TF_SERVICE_ACCOUNT"
fi

require_env TF_STATE_BUCKET
case "$action" in
  init)
    if (( $# )); then
      echo 'tfinit は追加引数を受け付けません。' >&2
      exit 1
    fi
    ;;
  plan|apply)
    require_env TF_VAR_project_id TF_VAR_inference_principal TF_VAR_billing_account_id \
      TF_VAR_monthly_budget TF_VAR_budget_email
    ;;
  *) exit 1 ;;
esac

# Keep automatic approval, saved plans and backend overrides out of these tasks.
if [[ -n ${TF_CLI_ARGS:-} || -n ${TF_CLI_ARGS_init:-} || -n ${TF_CLI_ARGS_apply:-} ]]; then
  echo 'TF_CLI_ARGS、TF_CLI_ARGS_init、TF_CLI_ARGS_apply を解除してください。' >&2
  exit 1
fi
if [[ $action == apply ]]; then
  for arg in "$@"; do
    case "$arg" in
      -no-color|-compact-warnings|-lock-timeout=*|-parallelism=*) ;;
      *)
        echo '対話確認のため apply の追加引数は README の一覧に限ります。' >&2
        exit 1
        ;;
    esac
  done
fi

# Recheck the selected bucket before using cached backend metadata.
terraform -chdir="$root" init -input=false -lockfile=readonly -backend-config="bucket=$TF_STATE_BUCKET"
if [[ $action != init ]]; then
  exec terraform -chdir="$root" "$action" "$@"
fi
