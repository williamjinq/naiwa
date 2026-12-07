#!/bin/sh
# npm run eval [-- promptfoo args]: run promptfoo, then push grades to Langfuse (harness/push.ts).
# Keeps promptfoo's exit code (non-zero when a case fails).
promptfoo eval --env-file .env --no-cache -o .promptfoo/latest.json "$@"
status=$?
node --env-file=.env --import tsx harness/push.ts .promptfoo/latest.json
exit $status
