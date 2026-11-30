;;; -*- lexical-binding: t; -*-
;;; init-k8s.el --- Owned Kubernetes inspection package

;; Keep the package independently loadable and lazy, using Magit's existing
;; magit-section/transient dependencies.  No kubectl process runs during init.
(add-to-list 'load-path
             (expand-file-name "../packages/k8s"
                               (file-name-directory (or load-file-name buffer-file-name))))
(autoload 'k8s "k8s" nil t)

(with-eval-after-load 'general
  (rata-leader
    :states '(normal visual)
    "ak"  '(:ignore t :which-key "kubernetes")
    "akk" '(k8s :which-key "cluster inspector")))

(provide 'init-k8s)
;;; init-k8s.el ends here
