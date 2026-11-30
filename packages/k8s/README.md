# k8s.el

A Kubernetes inspector for Emacs 29.1+, built with Magit sections and Transient.
The package is independent of Ratatoskr and does not use kubel. MIT licensed;
see the repository LICENSE. Runtime dependencies: `kubectl`, `magit-section`
4.0+, Transient 0.7+. Evil is optional; no package downloads occur at runtime.

Add this directory to `load-path`, then `(autoload 'k8s "k8s" nil t)`.
Run `M-x k8s`; in Ratatoskr, use `SPC a k k`. Restart Emacs or reload
`lisp/init-k8s.el` to activate the replacement in an existing session.
`C-u M-x k8s` opens another independent dashboard.

The dashboard captures your current kubectl context and initially lists all
namespaces. Context and namespace switches affect only that dashboard, never
kubeconfig. Authentication and configuration remain kubectl's responsibility.
If discovery fails, press `c` to select a context or reopen to retry. A missing
kubectl disables only this feature. Requests time out after 30 seconds by default.
Queries run independently, so an RBAC error for nodes does not hide your pods.
Empty results are normal. Refresh errors preserve previous results with a visible
error; those rows may be stale. Scope changes discard the previous scope's data
and cancel its requests. There is no background polling: press `g r` to refresh.

The overview groups pods, deployments, StatefulSets, DaemonSets, services,
ingresses, config maps, jobs, CronJobs, events and nodes. Pods appear beneath
colored, foldable namespace subheadings with pod counts; their rows show name
and a short status. Other resource rows show namespace, name and status.
Customize the `k8s-namespace-heading` face to change the namespace color.
Pod status and readiness text show health: red for failures (including current container and
init-container errors), yellow for starting or unready pods, green when the
pod's Ready condition is true, and muted for successful completion or normal
termination. Failure reasons appear in the status text. Completed jobs display
`Completed` rather than a misleading readiness count. Historical restarts alone
do not mark a recovered pod as failing. Customize the `k8s-pod-error`,
`k8s-pod-warning`, `k8s-pod-ready`, and `k8s-pod-finished` faces for these colors.
Pod names and restart counts retain the default text color.
`r` selects any resource type, including CRDs (use the
full plural/group name when ambiguous); `o` restores the overview. Secrets are
available only when explicitly requested with `r`, and YAML may contain sensitive
values. Data stays in Emacs buffers; this package does not save query results.

| Key | Action |
| --- | --- |
| `?` | Transient action menu |
| `j` / `k` | Evil line navigation |
| `]]` / `[[` | Next / previous section |
| `TAB` | Fold / expand a resource group |
| `g r` | Refresh |
| `c` / `n` / `A` | Context / namespace / all namespaces |
| `r` / `o` | Resource type / overview |
| `RET` / `y` | Describe / YAML for the resource at point |
| `l` / `L` | Last 500 log lines / follow logs; prompts for container |
| `p` | Pod or service port forward, bound to 127.0.0.1 |
| `x` | Interactive pod exec in Emacs term; prompts for container and command |
| `D` / `=` / `R` | Delete / scale / rollout restart |
| `a` | Apply a local manifest file |
| `q` | Close window |

All action bindings also work without Evil. Change operations and exec ask for
confirmation, naming the context and target. They run only when explicitly
invoked, with the target resource's namespace pinned even in all-namespace view.
Applying in all-namespace view uses namespaces from the manifest (kubectl's
context default applies when omitted). kubectl permissions still govern access;
there is no privilege escalation or automatic retry. Commands are argument
vectors, never shell strings. Exec uses a PTY; its command is split into arguments
without a local shell. To run a pipeline remotely, explicitly use `sh -c`.

Describe, YAML, logs, port forwarding and mutation output open separate buffers.
`K` stops the process in an output buffer; killing that buffer also stops it.
`q` only closes the window, so a hidden log stream or port forward remains active
until stopped or its buffer killed. Exec lives in a term buffer; kill it to stop.
Completed successful mutations refresh their originating dashboard. Output and
long-running streams are not persisted and may grow until stopped.

Customize `k8s-executable`, `k8s-request-timeout`, and `k8s-resource-types`.
This first version does not implement watch/reconnect, manifest editing, Helm,
metrics, resource creation wizards, multi-selection, or an embedded terminal.
Exec uses Emacs's existing terminal emulator.

Validation: `just test-k8s` runs isolated ERT tests against `fake-kubectl`.
It exercises process lifecycles, errors, stale results, scoping and confirmations;
no cluster, kubeconfig, credentials, or network is used. The same tests are
included in `just test` and the package is included in `just compile`.
Command behavior follows the [kubectl command reference](https://kubernetes.io/docs/reference/generated/kubectl/kubectl-commands).
