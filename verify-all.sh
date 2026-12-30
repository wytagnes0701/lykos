#!/bin/bash
# Run only local automated checks. Do not operate a user's live GUI or services.
set -euo pipefail
cd "$(dirname "$0")"
export LYKOS_SIGN_IDENTITY=-
python3 Acceptance/verify.py
./release-check.sh
./build-personal.sh
./Acceptance/personal-dmg.sh
echo "PASS — public tests, release candidate and Personal Edition disk image"
