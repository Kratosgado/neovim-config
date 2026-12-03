#!/usr/bin/env bash
# Headless tests for the parts of mini-files that don't need Helix.
set -euo pipefail
cd "$(dirname "$0")"
steel model-test.scm
