;;; -*- lexical-binding: t; -*-
;;; init-agent-team.el --- Opt-in engineering team entry points

;; Register commands only.  Merely loading the configuration must not query
;; Beads, load agent-shell, install a permission responder or create timers.
(dolist (command '(rata-team-dispatch rata-team-select-harness rata-team-start rata-team-status
                   rata-team-pause rata-team-resume rata-team-stop
                   rata-team-request-fixes rata-team-handoff rata-team-accept
                   rata-team-release rata-team-close-issue rata-team-integrate rata-team-review))
  (autoload command "rata-agent-team" nil t))

(provide 'init-agent-team)
;;; init-agent-team.el ends here
