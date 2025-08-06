#!/bin/bash

set -e
ORIGINAL_DIR="$(pwd)"

# Configuration
GITLAB_TOKEN="glpat-hfARcgZASyjASNSdWieu"
GITHUB_TOKEN=""
GITHUB_ORG="JA"
GITLAB_URL="https://codebase.viacom18.com"
REPO_CSV="repos.csv"
OUTPUT_DIR="output"
LOG_FILE="${ORIGINAL_DIR}/${OUTPUT_DIR}/log-$(date +"%Y%m%d_%H%M%S").log"

log_message() {
    local message="$1"
    local timestamp="[$(date +"%Y-%m-%d %H:%M:%S IST")]"
    echo "${timestamp} ${message}" | tee -a "${LOG_FILE}" 2>/dev/null || {
        echo "${timestamp} ${message} [WARNING: Failed to write to log file, using terminal only]"
    }
}

mkdir -p "${OUTPUT_DIR}" || { echo "ERROR: Failed to create output directory"; exit 1; }
log_message "INFO: Initialized output directory ${OUTPUT_DIR}"

[[ -f "$REPO_CSV" ]] || { log_message "ERROR: $REPO_CSV file not found"; exit 1; }
[[ -r "$REPO_CSV" ]] || { log_message "ERROR: $REPO_CSV file not readable"; exit 1; }

declare -a repo_paths
while IFS= read -r repo_path || [[ -n "$repo_path" ]]; do
    repo_path=$(echo "$repo_path" | sed 's/\r$//' | xargs)
    [[ -n "$repo_path" ]] && repo_paths+=("$repo_path")
done < "$REPO_CSV"

if [ ${#repo_paths[@]} -eq 0 ]; then
    log_message "ERROR: No valid repositories found in ${REPO_CSV}"
    exit 1
fi

TEMP_DIR="${ORIGINAL_DIR}/temp_migration_$(date +"%Y%m%d_%H%M%S")"
mkdir -p "${TEMP_DIR}" || { log_message "ERROR: Failed to create temp directory"; exit 1; }
cd "${TEMP_DIR}" || { log_message "ERROR: Failed to cd to temp directory"; exit 1; }

total_repos=${#repo_paths[@]}
failed_repos=0
log_message "INFO: Starting migration of ${total_repos} repositories"

for i in "${!repo_paths[@]}"; do
    repo_path="${repo_paths[$i]}"
    log_message "INFO: Starting migration of repository $((i+1))/${total_repos}: ${repo_path}"

    # Extract only the repository name (the part after the last slash)
    github_repo_name="${repo_path##*/}"
    
log_message "INFO: Initial GitHub repository name: ${github_repo_name}"
    
    # Check if repository already exists in the GitHub organization
    repo_exists_response=$(curl -s -H "Authorization: token ${GITHUB_TOKEN}" \
                          -H "Accept: application/vnd.github.v3+json" \
                          "https://api.github.com/repos/${GITHUB_ORG}/${github_repo_name}")
    
    if echo "$repo_exists_response" | grep -q '"id"'; then
        log_message "INFO: Repository ${github_repo_name} already exists, using transformed path name"
        # Transform GitLab path separators (/) to underscores (_)
        github_repo_name="${repo_path//\//_}"
        log_message "INFO: Transformed GitHub repository name: ${github_repo_name}"
    fi

    # Continue with migration process...

    (
        clone_url="${GITLAB_URL}/${repo_path}.git"
        log_message "INFO: Cloning from ${clone_url}"
        git clone --bare "https://${GITLAB_TOKEN}@${clone_url#https://}" "${github_repo_name}.git" || {
            log_message "ERROR: Failed to clone ${repo_path}"
            exit 1
        }

        cd "${github_repo_name}.git" || { log_message "ERROR: Failed to cd to cloned repo dir"; exit 1; }

        create_repo_payload=$(cat <<EOF
{
  "name": "${github_repo_name}",
  "private": true
}
EOF
)

        curl -s -H "Authorization: token ${GITHUB_TOKEN}" \
             -H "Accept: application/vnd.github.v3+json" \
             -X POST -d "${create_repo_payload}" \
             "https://api.github.com/orgs/${GITHUB_ORG}/repos" > /dev/null || {
            log_message "ERROR: Failed to create GitHub repo ${github_repo_name}"
            exit 1
        }

        github_repo_url="https://${GITHUB_TOKEN}@github.com/${GITHUB_ORG}/${github_repo_name}.git"

        if git remote | grep -q "^origin1$"; then
            git remote remove origin1
        fi
        git remote add origin1 "${github_repo_url}" || {
            log_message "ERROR: Failed to add GitHub remote"
            exit 1
        }

        git push --mirror origin1 || {
            log_message "ERROR: Failed to push to GitHub ${github_repo_name}"
            exit 1
        }

        cd ..
        log_message "SUCCESS: Migrated repository ${repo_path}"
    ) || {
        log_message "ERROR: Migration failed for repository ${repo_path}"
        ((failed_repos++))
        continue
    }
done

cd "${ORIGINAL_DIR}"
rm -rf "${TEMP_DIR}" && log_message "SUCCESS: Removed temp directory ${TEMP_DIR}"

if [ $failed_repos -eq 0 ]; then
    log_message "Migration completed successfully - all ${total_repos} repositories migrated"
else
    log_message "Migration completed with ${failed_repos} failures out of ${total_repos} repositories"
fi
