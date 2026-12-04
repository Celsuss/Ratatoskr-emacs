# just/test.just — linting and test suites.
#
# `compile' and `batch' live in just/emacs.just; imports are flat, so `test'
# depending on them across files resolves normally.

# Run convention linting (fast, no Emacs needed)
lint:
    ./scripts/lint.sh

# Run ERT tests (keybinding safety + module health + no-littering)
# stdin is /dev/null on purpose: a load-time prompt (vterm's "Compile
# vterm-module?") then errors out instead of hanging on a socket (FAIL-0022).
test-ert:
    {{emacs_bin}} --init-directory {{init_dir}} --batch \
        -l ert \
        -l tests/run-tests.el < /dev/null

# Standalone owned Kubernetes UI; fake kubectl only, no cluster or credentials.
test-k8s:
    {{emacs_bin}} -Q --batch -L packages/k8s \
        -L elpaca/builds/magit-section -L elpaca/builds/transient \
        -L elpaca/builds/compat -L elpaca/builds/cond-let -L elpaca/builds/llama \
        -l k8s-tests -f ert-run-tests-batch-and-exit < /dev/null

# Render the "w" work agenda over org fixtures and assert on the visible lines.
# Separate from `test-ert': it puts org-super-agenda on load-path by hand, because
# elpaca never activates an `:after org' package in batch. Fixtures live in
# temporary-file-directory — this touches nothing under second-brain.
test-work-agenda:
    {{emacs_bin}} --init-directory {{init_dir}} --batch \
        -l ert \
        -l tests/work-agenda-render.el

# Runs real processes and timers, so it is kept out of `test'.
# Drive the claude-loop state machine against a stub CLI (no API calls).
test-claude-loop:
    RATA_ROOT={{init_dir}} {{emacs_bin}} -Q --batch -l tests/claude-loop-e2e.el

# The claude-loop agent-shell (ACP) backend, end to end against a scripted stub
# ACP agent (tests/fake-claude-acp, python3).  Loads agent-shell, acp and
# shell-maker from elpaca/builds, so it is run by hand, not part of `test'.
test-claude-loop-acp:
    RATA_ROOT={{init_dir}} {{emacs_bin}} -Q --batch -l tests/claude-loop-acp-e2e.el

# Isolated team pipeline through the real ACP client and scripted agents.
test-agent-team:
    python3 tests/team-file-tools-tests.py
    RATA_ROOT={{init_dir}} {{emacs_bin}} -Q --batch -l tests/agent-team-e2e.el

# Optional installed Codex check: isolated fixture config, no authentication/inference.
# Set RATA_TEAM_CODEX_TEST_BINARY to an existing reviewed native executable.
test-agent-team-codex-policy:
    python3 tests/team-codex-policy-smoke.py

# Owned MCP protocol and Emacs endpoint; real sockets in disposable instances.
test-owned-mcp:
    python3 -B packages/rata-mcp-core/test_core.py
    {{emacs_bin}} -Q --batch -L packages/rata-emacs-mcp -l packages/rata-emacs-mcp/tests.el
    RATA_MCP_TEST_EMACS={{emacs_bin}} python3 -B packages/rata-emacs-mcp/test_bridge.py

# Helper spawn/send through the real ACP client and local fake adapter.
test-agent-api:
    RATA_ROOT={{init_dir}} {{emacs_bin}} -Q --batch -l tests/agent-api-e2e.el

# Owned MCP endpoint dispatch against temporary fixture buffers; no socket/model.
test-agent-api-mcp:
    {{emacs_bin}} -Q --batch -L lisp -L packages/rata-emacs-mcp \
        -l tests/agent-api-mcp-tests.el

# Full history through real agent-shell/ACP and a synthetic local agent.
test-agent-history:
    {{emacs_bin}} -Q --batch -L lisp -L elpaca/builds/agent-shell \
        -L elpaca/builds/acp -L elpaca/builds/shell-maker \
        -l tests/agent-history-tests.el --eval '(rata-history-test-install)' \
        -f ert-run-tests-batch-and-exit < /dev/null

# Set RATA_HISTORY_BASELINE=1 for upstream; TURNS/CHUNKS tune the fixture.
benchmark-agent-history:
    RATA_ROOT={{init_dir}} {{emacs_bin}} -Q --batch -l tests/agent-history-benchmark.el

# Exercise Git hooks in throwaway repos with a fake bd (no network or database).
test-git-hooks:
    python3 tests/git-hooks-tests.py

# Strict-startup warning classification with fixture output, no Emacs processes.
test-startup-check:
    python3 tests/startup-check-tests.py

# Run all tests (lint + compile + startup + ERT + Git hooks)
test: lint compile batch test-ert test-work-agenda test-git-hooks test-startup-check test-owned-mcp test-agent-api-mcp
