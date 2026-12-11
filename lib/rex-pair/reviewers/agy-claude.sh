# shellcheck shell=bash
# Reviewer adapter: agy (Google's Antigravity CLI) on a Claude model. agy keeps two quotas,
# "Gemini Models" and "Claude and GPT models" (agy usage), so when the agy reviewer hits
# its Gemini limit, a review can fall back to this one (REX_PAIR_FALLBACK=agy-claude,...).
#
# Everything but the name and the model is agy.sh's: the same read-only settings, sandbox,
# config checks and event parsing. agy's model names carry the effort
# (claude-opus-5-5-medium), so REX_PAIR_AGY_CLAUDE_MODEL alone sets both.
# Contract: see reviewers/codex.sh.

# shellcheck source=agy.sh
. "${BASH_SOURCE[0]%/*}/agy.sh"

# shellcheck disable=SC2034 # read by round.sh and doctor
REVIEWER_NAME=agy-claude
# shellcheck disable=SC2034
AGY_MODEL_VAR=REX_PAIR_AGY_CLAUDE_MODEL AGY_EFFORT_VAR=REX_PAIR_AGY_CLAUDE_EFFORT
# shellcheck disable=SC2034
REVIEWER_MODEL="${REX_PAIR_AGY_CLAUDE_MODEL:-claude-opus-5-5-medium}"
# shellcheck disable=SC2034
REVIEWER_EFFORT="${REX_PAIR_AGY_CLAUDE_EFFORT:-}"
