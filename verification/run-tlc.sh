#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf '%s\n' 'Usage: verification/run-tlc.sh [--mutations|--diagnostics] [Model [Invariant]]' >&2
    exit 2
}

mutation=false
config_extension=cfg
if [[ ${1:-} == --mutations ]]; then
    mutation=true
    shift
elif [[ ${1:-} == --diagnostics ]]; then
    config_extension=diagnostic
    shift
fi
[[ $# -le 2 ]] || usage
model_filter=${1:-}
invariant_filter=${2:-}

verification_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
jar=${TLA2TOOLS_JAR:-/var/tmp/agent-work/tla2tools/tla2tools.jar}
if [[ ! -r "$jar" ]]; then
    printf 'TLC jar is unreadable at %s\n' "$jar" >&2
    exit 2
fi
jar=$(cd -- "$(dirname -- "$jar")" && printf '%s/%s\n' "$PWD" "$(basename -- "$jar")")
scratch=$(mktemp -d "${TMPDIR:-/var/tmp}/deckbar-tlc.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

matched=false
result=0

if ! $mutation && [[ $config_extension == cfg && -z $invariant_filter ]]; then
    declare -a models=()
    declare -a pids=()
    declare -a status_files=()
    max_jobs="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)"
    if [[ $max_jobs -gt 4 ]]; then
        max_jobs=4
    elif [[ $max_jobs -lt 1 ]]; then
        max_jobs=1
    fi

    wait_one() {
        local idx="$1"
        wait "${pids[$idx]}" || true
    }

    active=0
    for config in "$verification_dir"/tla/*."$config_extension"; do
        model=$(basename -- "$config" ".$config_extension")
        [[ -z $model_filter || $model == "$model_filter" ]] || continue
        grep -q '^INVARIANT ' "$config" || continue
        matched=true
        run_dir="$scratch/$model"
        mkdir -p -- "$run_dir"
        cp -- "$verification_dir/tla/$model.tla" "$config" "$run_dir/"
        status_file="$run_dir/status"
        models+=("$model")
        status_files+=("$status_file")
        (
            tlc_status=0
            (cd -- "$run_dir" && java -XX:+UseParallelGC -cp "$jar" tlc2.TLC \
                -workers 1 -fp 0 -config "$model.cfg" "$model.tla") > "$run_dir/tlc.log" 2>&1 || tlc_status=$?
            printf '%s\n' "$tlc_status" > "$status_file"
        ) &
        pids+=($!)
        active=$((active + 1))
        if [[ $active -ge $max_jobs ]]; then
            wait_one $((${#pids[@]} - max_jobs))
            active=$((active - 1))
        fi
    done

    for i in "${!models[@]}"; do
        wait_one "$i"
        model="${models[$i]}"
        run_dir="$scratch/$model"
        tlc_status="$(cat -- "${status_files[$i]}")"
        printf '\n=== %s (all invariants, mutation=false) ===\n' "$model"
        cat -- "$run_dir/tlc.log"
        if [[ $tlc_status == 12 ]] && grep -Eq 'Invariant .+ is violated\.' "$run_dir/tlc.log"; then
            if [[ $result != 2 ]]; then
                result=1
            fi
        elif [[ $tlc_status == 0 ]] && grep -Fq 'Model checking completed. No error has been found.' "$run_dir/tlc.log"; then
            :
        else
            printf 'Unexpected TLC result for %s (exit %s)\n' "$model" "$tlc_status" >&2
            result=2
        fi
    done
else
    for config in "$verification_dir"/tla/*."$config_extension"; do
        model=$(basename -- "$config" ".$config_extension")
        [[ -z $model_filter || $model == "$model_filter" ]] || continue
        while read -r kind invariant rest; do
            [[ $kind == INVARIANT ]] || continue
            [[ -z $invariant_filter || $invariant == "$invariant_filter" ]] || continue
            run_dir="$scratch/$model/$invariant"
            mkdir -p -- "$run_dir"
            if $mutation; then
                mutation_status=0
                python3 "$verification_dir/mutate-model.py" "$verification_dir/tla/$model.tla" "$run_dir/$model.tla" "$invariant" || mutation_status=$?
                if [[ $mutation_status == 3 ]]; then
                    continue
                fi
                [[ $mutation_status == 0 ]] || exit 2
            else
                cp -- "$verification_dir/tla/$model.tla" "$run_dir/"
            fi
            matched=true
            awk -v invariant="$invariant" '$1 != "INVARIANT" || $2 == invariant' "$config" > "$run_dir/$model.cfg"

            printf '\n=== %s.%s (mutation=%s) ===\n' "$model" "$invariant" "$mutation"
            tlc_status=0
            (cd -- "$run_dir" && java -XX:+UseParallelGC -cp "$jar" tlc2.TLC \
                -workers 1 -fp 0 -config "$model.cfg" "$model.tla") > "$run_dir/tlc.log" 2>&1 || tlc_status=$?
            cat -- "$run_dir/tlc.log"
            if [[ $tlc_status == 12 ]] && grep -Fq "Invariant $invariant is violated." "$run_dir/tlc.log"; then
                if ! $mutation && [[ $result != 2 ]]; then
                    result=1
                fi
            elif [[ $tlc_status == 0 ]] && ! $mutation && grep -Fq 'Model checking completed. No error has been found.' "$run_dir/tlc.log"; then
                :
            else
                printf 'Unexpected TLC result for %s.%s (exit %s)\n' "$model" "$invariant" "$tlc_status" >&2
                result=2
            fi
        done < "$config"
    done
fi

if ! $matched; then
    printf 'No check matched the requested model, invariant and mode\n' >&2
    exit 2
fi
exit "$result"
