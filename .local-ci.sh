#!/bin/sh
# Local pre-push gate (dev-tools local-ci): swift.yml needs a pull request context, so the package's tests run here.
set -e
swift test
