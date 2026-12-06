;;; herdr-core.el --- herdr-core (hc) agents in Emacs/Ghostel -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Ngoc Nguyen, David Awad

;; Author: Ngoc Nguyen, David Awad <me@davidaw.ad>
;; Version: 0.4.0
;; Package-Requires: ((emacs "30.1") (transient "0.4") (vui "1.4") (vuistack-table "0.2"))
;; Keywords: terminals, tools
;; URL: https://gitlab.com/davidawad/herdr-core.el
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; An Emacs client for herdr-core (hc): every agent on every machine
;; the core reaches (this host, ssh machines, pod machines), with its
;; OSC 7501 status.  It talks to hc only (`hc events/ls/get/read/send/
;; run/attach/wait/...  --json'; `hc schema' is the OpenRPC spec).
;; Derived from emacs-herdr by Ngoc Nguyen
;; (https://github.com/baongoc124/emacs-herdr, e2ea729, 2026-10-12,
;; GPL-3.0-or-later), ported to talk to hc instead of the herdr TUI.
;;
;; Seeing agents
;;   `herdr-core-agents'          live list (a vuistack-table), grouped and sorted as you like
;;   `herdr-core-mode'            event stream, mode-line count, notifications
;;   `herdr-core-menu'            transient menu of everything below
;; Switching
;;   `herdr-core-switch-agent'    attention-sorted picker
;;   `herdr-core-next-agent', `herdr-core-previous-agent', `herdr-core-last-agent'
;;   `herdr-core-goto-blocked', `herdr-core-next-attention'
;;   `herdr-core-switch-machine', `herdr-core-switch-space', `herdr-core-switch-tab'
;; Attaching
;;   `herdr-core-attach-agent', `herdr-core-observe-agent', `herdr-core-attach-terminal'
;;   `herdr-core-attach-several', `herdr-core-attach-group'  side by side
;;   `herdr-core-read-agent'      screen and history, links/files/images/diffs rendered
;; Talking
;;   `herdr-core-send-region', `herdr-core-submit-region', `herdr-core-send-keys',
;;   `herdr-core-interrupt-agent', `herdr-core-put-file', `herdr-core-wait-agent',
;;   `herdr-core-rename-agent', `herdr-core-kill-agent'
;; Starting
;;   `herdr-core-new-agent'       through `herdr-core-launcher' (hc run)
;;
;; State comes pushed from `hc events --json' (a snapshot line, then one
;; line per change; `missed' is a fresh snapshot); `herdr-core-refresh-policy'
;; can poll `hc ls' instead, or while the stream is down.  Buffers carry
;; the session's one name: the `session.title' label,
;; `*hc: juniper · build-7 - Fix it*', else the hc address.  Every behavior
;; is a defcustom or hook, in one customize group per area under
;; `herdr-core'; README.org lists them all.

;;; Code:

(require 'ansi-color)
(require 'button)
(require 'cl-lib)

(cl-deftype mixed () 't)
(require 'format-spec)
(require 'project)
(require 'seq)
(require 'subr-x)
(require 'transient)
(require 'vc-git)
(require 'vui)
(require 'vuistack-table)

(declare-function ghostel-exec "ghostel" (buffer program &optional args identity))
(declare-function ghostel-mode "ghostel" ())
(declare-function term-exec "term" (buffer name command startfile switches))
(declare-function evil-local-set-key "evil-core" (state key def))
(declare-function term-mode "term" ())
(declare-function term-char-mode "term" ())
(declare-function notifications-notify "notifications" (&rest params))
(declare-function diff-mode "diff-mode" ())
(defvar ghostel-keymap-exceptions)
(defvar ghostel--process)
(defvar herdr-core-mode)
(defvar herdr-core-command-map)

;;; Customization groups

(defgroup herdr-core nil
  "herdr-core agents in Emacs."
  :group 'tools
  :prefix "herdr-core-")

(defgroup herdr-core-backend nil
  "How herdr-core runs hc."
  :group 'herdr-core)

(defgroup herdr-core-events nil
  "How herdr-core learns about changes: the hc event stream, or polling."
  :group 'herdr-core)

(defgroup herdr-core-agents nil
  "Which terminals are agents, and what they are called."
  :group 'herdr-core)

(defgroup herdr-core-list nil
  "The agent list buffer: columns, sorting, grouping."
  :group 'herdr-core)

(defgroup herdr-core-picker nil
  "Picking and switching agents."
  :group 'herdr-core)

(defgroup herdr-core-display nil
  "Attach buffers, display actions and window layouts."
  :group 'herdr-core)

(defgroup herdr-core-render nil
  "Rendering what agents produce in read buffers."
  :group 'herdr-core)

(defgroup herdr-core-launcher nil
  "Starting new agents."
  :group 'herdr-core)

(defgroup herdr-core-notify nil
  "Notifications and the mode line."
  :group 'herdr-core)

(defgroup herdr-core-keys nil
  "Keys and the transient menu."
  :group 'herdr-core)

(defgroup herdr-core-faces nil
  "Faces of herdr-core."
  :group 'herdr-core
  :group 'faces)

;;; Backend

;; (herdr-core-executable :: mixed)
(defcustom herdr-core-executable "hc"
  "The herdr-core CLI."
  :type 'string
  :group 'herdr-core-backend)

;; (herdr-core-executable-args :: mixed)
(defcustom herdr-core-executable-args nil
  "Arguments put before every hc command.
With `herdr-core-executable' \"ssh\" and this (\"box\" \"hc\"), every
call goes to box's hc."
  :type '(repeat string)
  :group 'herdr-core-backend)

;; (herdr-core-process-environment :: mixed)
(defcustom herdr-core-process-environment nil
  "Extra VAR=VALUE entries in the environment of every hc process."
  :type '(repeat string)
  :group 'herdr-core-backend)

;; (herdr-core-start-core :: mixed)
(defcustom herdr-core-start-core 'ask
  "What to do when the hc core is not running and a command needs it."
  :type '(choice (const :tag "Ask" ask)
                 (const :tag "Start it" always)
                 (const :tag "Fail" never))
  :group 'herdr-core-backend)

;;; Events

;; (herdr-core-refresh-policy :: mixed)
(defcustom herdr-core-refresh-policy 'events
  "How the agent state is kept current.
`events': follow `hc events --json' (pushed), restarting it when it ends.
`events+poll': the same, and poll `hc ls' while the stream is down.
`poll': only poll `hc ls --json' every `herdr-core-poll-interval' seconds."
  :type '(choice (const :tag "hc events (push)" events)
                 (const :tag "hc events, poll while it is down" events+poll)
                 (const :tag "Poll hc ls" poll))
  :group 'herdr-core-events)

;; (herdr-core-poll-interval :: mixed)
(defcustom herdr-core-poll-interval 10
  "Seconds between polls of `hc ls' (see `herdr-core-refresh-policy')."
  :type 'number
  :group 'herdr-core-events)

;; (herdr-core-poll-details :: mixed)
(defcustom herdr-core-poll-details t
  "Non-nil completes each polled terminal with `hc get' (blocked kind, labels).
Nil polls only `hc ls', one call however many terminals there are."
  :type 'boolean
  :group 'herdr-core-events)

;; (herdr-core-reconnect-delay :: mixed)
(defcustom herdr-core-reconnect-delay 5
  "Seconds before a dropped event stream is started again."
  :type 'number
  :group 'herdr-core-events)

;; (herdr-core-refresh-delay :: mixed)
(defcustom herdr-core-refresh-delay 0.2
  "Seconds to gather a burst of events into one redraw."
  :type 'number
  :group 'herdr-core-events)

;; (herdr-core-snapshot-timeout :: mixed)
(defcustom herdr-core-snapshot-timeout 2
  "Seconds a picker waits for the stream's snapshot before asking `hc ls'."
  :type 'number
  :group 'herdr-core-events)

;; (herdr-core-event-functions :: mixed)
(defcustom herdr-core-event-functions nil
  "Functions called with each parsed message of the event stream, after it applies."
  :type 'hook
  :group 'herdr-core-events)

;; (herdr-core-refresh-hook :: mixed)
(defcustom herdr-core-refresh-hook nil
  "Hook run after the list buffer, buffer names and mode line are redrawn."
  :type 'hook
  :group 'herdr-core-events)

;;; Agents

;; (herdr-core-labelled-only :: mixed)
(defcustom herdr-core-labelled-only nil
  "Non-nil shows only terminals with a `herdr-core-space-label' (the Herdr app's)."
  :type 'boolean
  :group 'herdr-core-agents)

;; (herdr-core-show-finished :: mixed)
(defcustom herdr-core-show-finished nil
  "Non-nil also shows finished terminals."
  :type 'boolean
  :group 'herdr-core-agents)

;; (herdr-core-hidden-machines :: mixed)
(defcustom herdr-core-hidden-machines nil
  "Machines whose terminals are never shown (\"local\" is this host)."
  :type '(repeat string)
  :group 'herdr-core-agents)

;; (herdr-core-filter-functions :: mixed)
(defcustom herdr-core-filter-functions nil
  "Predicates on an agent alist; an agent is shown only when all return non-nil."
  :type 'hook
  :group 'herdr-core-agents)

;; (herdr-core-title-label :: mixed)
(defcustom herdr-core-title-label "session.title"
  "The label holding a session's one name."
  :type 'string
  :group 'herdr-core-agents)

;; (herdr-core-space-label :: mixed)
(defcustom herdr-core-space-label "herdr.space"
  "The label naming a terminal's space (the Herdr app's sidebar)."
  :type 'string
  :group 'herdr-core-agents)

;; (herdr-core-tab-label :: mixed)
(defcustom herdr-core-tab-label "herdr.tab"
  "The label naming a terminal's tab within its space."
  :type 'string
  :group 'herdr-core-agents)

;; (herdr-core-name-sources :: mixed)
(defcustom herdr-core-name-sources '(session tab name address)
  "Where an agent's display name comes from, the first non-empty one.
Each is an agent key (session, tab, name, address, kind, space) or a
label name string."
  :type '(repeat (choice symbol string))
  :group 'herdr-core-agents)

;; (herdr-core-name-function :: mixed)
(defcustom herdr-core-name-function #'herdr-core-default-name
  "Function of an agent alist returning its display name."
  :type 'function
  :group 'herdr-core-agents)

;; (herdr-core-buffer-name-function :: mixed)
(defcustom herdr-core-buffer-name-function #'herdr-core-default-buffer-name
  "Function of (KIND TITLE) returning a buffer's base name.
KIND is nil (attach), \"observe\" or \"read\"; TITLE is `herdr-core-title'."
  :type 'function
  :group 'herdr-core-agents)

;; (herdr-core-status-glyphs :: mixed)
(defcustom herdr-core-status-glyphs
  '(("blocked" . "●") ("error" . "✗") ("done" . "✓") ("working" . "◐")
    ("idle" . "·") ("unknown" . "?"))
  "Glyph per status, in header lines and the glyph column."
  :type '(alist :key-type string :value-type string)
  :group 'herdr-core-agents)

;; (herdr-core-status-priority :: (list (list mixed)))
(defcustom herdr-core-status-priority
  '(("blocked" . 0) ("error" . 1) ("done" . 2) ("working" . 3) ("idle" . 4) ("unknown" . 5))
  "Attention order of statuses: lower comes first."
  :type '(alist :key-type string :value-type integer)
  :group 'herdr-core-agents)

;; (herdr-core-attention-statuses :: mixed)
(defcustom herdr-core-attention-statuses '("blocked" "error" "done")
  "Statuses `herdr-core-next-attention' stops at."
  :type '(repeat string)
  :group 'herdr-core-agents)

;; (herdr-core-pod-machine-regexp :: mixed)
(defcustom herdr-core-pod-machine-regexp "-a[0-9]+\\'"
  "Machine names matching this are pods (a pod's machine name such as pod-x-a1)."
  :type 'regexp
  :group 'herdr-core-agents)

;; (herdr-core-machine-kind-function :: mixed)
(defcustom herdr-core-machine-kind-function #'herdr-core-machine-kind
  "Function of (NAME RECORD) returning a machine's kind string.
RECORD is its `hc machine ls' entry or nil; the default gives local,
pod, command (a --via machine) or ssh."
  :type 'function
  :group 'herdr-core-agents)

;;; List

;; (herdr-core-list-columns :: mixed)
(defcustom herdr-core-list-columns
  '(("Status" 9 herdr-core-column-status)
    ("Session" 44 herdr-core-column-name)
    ("Kind" 8 herdr-core-column-kind)
    ("Machine" 16 herdr-core-column-machine)
    ("Space" 14 herdr-core-column-space)
    ("Address" 0 herdr-core-column-address))
  "Columns of the agent list table: (TITLE WIDTH FUNCTION [PROPS]).
FUNCTION gets the agent alist and returns the cell's string.  Built in,
each `herdr-core-column-' and: status, glyph, name, kind, machine,
space, tab, cwd, message, age, address.  WIDTH is the column's least
width; it grows to its widest cell, up to `vuistack-table-max-auto-width'.
PROPS, a plist of `vuistack-table' column keys (:hidden t,
:sort-fn, :aggregation, :action ...), goes into the column spec."
  :type '(repeat (choice (list (string :tag "Title") (natnum :tag "Width") (function :tag "Cell"))
                         (list (string :tag "Title") (natnum :tag "Width") (function :tag "Cell")
                               (plist :tag "vuistack-table column keys"))))
  :group 'herdr-core-list)

;; (herdr-core-sort-predicate :: mixed)
(defcustom herdr-core-sort-predicate #'herdr-core-sort-by-attention
  "Predicate of two agents ordering every list, picker and cycle.
In the list table, attention is the default multi-sort (attention, then
most recent change) and most recent the change column, sorted descending;
any other predicate orders the rows the table starts from."
  :type '(choice (const :tag "Attention, then most recent" herdr-core-sort-by-attention)
                 (const :tag "Most recent change" herdr-core-sort-by-recent)
                 (const :tag "Name" herdr-core-sort-by-name)
                 (const :tag "Machine, then attention" herdr-core-sort-by-machine)
                 (const :tag "Address" herdr-core-sort-by-address)
                 function)
  :group 'herdr-core-list)

;; (herdr-core-group-by :: mixed)
(defcustom herdr-core-group-by nil
  "What the agent list (and picker) groups by.
nil: no groups; `machine', `space', `tab', `kind', `status'; (label KEY):
that label; or a function of an agent returning its group name.  In the
list it is the table's grouping, on a group column of its own."
  :type '(choice (const :tag "No groups" nil)
                 (const machine) (const space) (const tab) (const kind) (const status)
                 (list :tag "Label" (const label) string)
                 function)
  :group 'herdr-core-list)

;; (herdr-core-group-order :: mixed)
(defcustom herdr-core-group-order 'first
  "Order of groups: `first' by their first agent (attention), `name' by name."
  :type '(choice (const :tag "By first agent" first) (const :tag "By name" name))
  :group 'herdr-core-list)

;; (herdr-core-group-header-function :: mixed)
(defcustom herdr-core-group-header-function #'herdr-core-group-header
  "Function of (GROUP AGENTS) returning the text of a group's row.
The table adds the count of agents after it, and the status columns
count the agents needing attention."
  :type 'function
  :group 'herdr-core-list)

;; (herdr-core-list-page-size :: mixed)
(defcustom herdr-core-list-page-size nil
  "Agents per page of the list table, or nil for one page."
  :type '(choice (const :tag "One page" nil) natnum)
  :group 'herdr-core-list)

;; (herdr-core-list-table-props :: mixed)
(defcustom herdr-core-list-table-props '(:zebra t)
  "Extra `vuistack-table' props of the agent list, a plist.
Each key here replaces the list's own (:zebra, :page-size, :empty,
:sticky-header ...), except :id, :columns, :rows and :row-id, which the
list needs and always sets itself."
  :type '(plist :tag "vuistack-table props")
  :group 'herdr-core-list)

;; (herdr-core-list-summary-function :: mixed)
(defcustom herdr-core-list-summary-function #'herdr-core-list-summary
  "Function of the listed AGENTS returning the list's summary line, or nil.
The line shows above the table; a nil function or result shows none."
  :type '(choice (const :tag "No summary line" nil) function)
  :group 'herdr-core-list)

;; (herdr-core-agents-evil-keys :: mixed)
(defcustom herdr-core-agents-evil-keys t
  "Non-nil: the list's keys win in Evil's normal and motion states.
Evil owns RET and the letters there, so without this RET runs
`evil-ret' and `a' does nothing.  Keys in
`herdr-core-agents-evil-skip-keys' stay Evil's."
  :type 'boolean
  :group 'herdr-core-list)

;; (herdr-core-agents-evil-skip-keys :: mixed)
(defcustom herdr-core-agents-evil-skip-keys '("g" "G" "A" "R" "h" "j" "k" "l")
  "Keys of the list the Evil bindings leave alone (as `kbd' strings).
By default the board-motion keys (g top, G bottom, A end of line,
R reload) and the hjkl motions.  `k' (kill) stays on the mode map,
so it still kills in Emacs state (C-z k)."
  :type '(repeat string)
  :group 'herdr-core-list)

;;; Picker

;; (herdr-core-candidate-function :: mixed)
(defcustom herdr-core-candidate-function #'herdr-core-format-candidate
  "Function of an agent returning its picker candidate string."
  :type 'function
  :group 'herdr-core-picker)

;; (herdr-core-picker-group-by :: mixed)
(defcustom herdr-core-picker-group-by 'list
  "Completion groups in the picker: `list' follows `herdr-core-group-by',
nil groups nothing, else a value as in `herdr-core-group-by'."
  :type '(choice (const :tag "As the list" list)
                 (const :tag "No groups" nil)
                 (const machine) (const space) (const tab) (const kind) (const status)
                 function)
  :group 'herdr-core-picker)

;; (herdr-core-completing-read-function :: mixed)
(defcustom herdr-core-completing-read-function 'completing-read
  "The `completing-read' herdr-core uses."
  :type 'function
  :group 'herdr-core-picker)

;; (herdr-core-cycle-scope :: mixed)
(defcustom herdr-core-cycle-scope 'all
  "What `herdr-core-next-agent' and `herdr-core-previous-agent' cycle through:
`all' agents, or those on the current agent's `machine', `space' or `tab'."
  :type '(choice (const all) (const machine) (const space) (const tab))
  :group 'herdr-core-picker)

;;; Display

;; (herdr-core-terminal-function :: mixed)
(defcustom herdr-core-terminal-function #'herdr-core-terminal
  "Function of (NAME PROGRAM ARGS &optional ACTION) that runs PROGRAM in a
terminal buffer NAME, displays it with `display-buffer' ACTION and
returns the buffer."
  :type 'function
  :group 'herdr-core-display)

;; (herdr-core-display-actions :: mixed)
(defcustom herdr-core-display-actions
  '((attach . ((display-buffer-same-window)))
    (observe . ((display-buffer-same-window)))
    (switch . ((display-buffer-same-window)))
    (launch . ((display-buffer-same-window)))
    (picker . ((display-buffer-same-window)))
    (list . ((display-buffer-same-window)))
    (read . nil)
    (show . ((display-buffer-reuse-window display-buffer-use-some-window
              display-buffer-pop-up-window)
             (inhibit-same-window . t))))
  "`display-buffer' action per context.
attach/observe: a picked agent; switch: next/previous/blocked; launch:
a new agent; picker: *herdr-core*; list: the agent list; read: read
buffers; show: a notification click (never the selected window)."
  :type '(alist :key-type symbol :value-type sexp)
  :group 'herdr-core-display)

;; (herdr-core-layout :: mixed)
(defcustom herdr-core-layout 'columns
  "How `herdr-core-attach-several' arranges agents side by side:
`columns', `rows', `grid', or a function of a list of agents that
shows them (and may call `herdr-core-attach-in-window')."
  :type '(choice (const columns) (const rows) (const grid) function)
  :group 'herdr-core-display)

;; (herdr-core-layout-max :: mixed)
(defcustom herdr-core-layout-max 4
  "Most agents shown side by side."
  :type 'natnum
  :group 'herdr-core-display)

;; (herdr-core-layout-delete-other-windows :: mixed)
(defcustom herdr-core-layout-delete-other-windows t
  "Non-nil makes a side-by-side layout fill the frame; nil splits the selected window."
  :type 'boolean
  :group 'herdr-core-display)

;; (herdr-core-attach-history :: number)
(defcustom herdr-core-attach-history 0
  "Scrollback lines `hc attach' shows first (its --history)."
  :type 'natnum
  :group 'herdr-core-display)

;; (herdr-core-attach-header-line :: mixed)
(defcustom herdr-core-attach-header-line t
  "Show a clickable strip of all agents in the header line of attach buffers.
Agents are sorted by attention (blocked first); clicking one switches to it."
  :type 'boolean
  :group 'herdr-core-display)

;; (herdr-core-header-label-width :: mixed)
(defcustom herdr-core-header-label-width 16
  "Maximum characters per agent label in the attach buffer header line."
  :type 'natnum
  :group 'herdr-core-display)

;; (herdr-core-header-label-function :: mixed)
(defcustom herdr-core-header-label-function #'herdr-core-header-label
  "Function of an agent returning its header-line label."
  :type 'function
  :group 'herdr-core-display)

;; (herdr-core-attach-hook :: mixed)
(defcustom herdr-core-attach-hook nil
  "Hook run in each new attach buffer."
  :type 'hook
  :group 'herdr-core-display)

;; (herdr-core-read-lines :: mixed)
(defcustom herdr-core-read-lines 500
  "History lines `herdr-core-read-agent' shows above the screen."
  :type 'natnum
  :group 'herdr-core-display)

;; (herdr-core-wait-timeout :: mixed)
(defcustom herdr-core-wait-timeout nil
  "Seconds `herdr-core-wait-agent' waits before hc checks in (its --timeout);
nil is hc's own default (config `wait_timeout', else 180)."
  :type '(choice (const :tag "hc's default" nil) natnum)
  :group 'herdr-core-display)

;; (herdr-core-read-follow :: mixed)
(defcustom herdr-core-read-follow t
  "Non-nil reads an agent again when its turn or status changes."
  :type 'boolean
  :group 'herdr-core-display)

;; (herdr-core-read-hook :: mixed)
(defcustom herdr-core-read-hook nil
  "Hook run in a read buffer after it is filled and rendered."
  :type 'hook
  :group 'herdr-core-display)

;;; Render

;; (herdr-core-renderers :: mixed)
(defcustom herdr-core-renderers
  '(herdr-core-render-ansi herdr-core-render-diffs herdr-core-render-links
    herdr-core-render-images herdr-core-render-files)
  "Functions of (BEG END AGENT) that decorate a read buffer's text, in order.
Built in: `herdr-core-render-ansi', `herdr-core-render-diffs',
`herdr-core-render-links', `herdr-core-render-images', `herdr-core-render-files'."
  :type 'hook
  :group 'herdr-core-render)

;; (herdr-core-url-regexp :: mixed)
(defcustom herdr-core-url-regexp "\\bhttps?://[^][[:space:]<>\"'`()]+[^][[:space:]<>\"'`().,;:!?]"
  "URLs `herdr-core-render-links' makes into buttons."
  :type 'regexp
  :group 'herdr-core-render)

;; (herdr-core-browse-url-function :: mixed)
(defcustom herdr-core-browse-url-function #'browse-url
  "Function of a URL that opens it."
  :type 'function
  :group 'herdr-core-render)

;; (herdr-core-file-regexp :: mixed)
(defcustom herdr-core-file-regexp
  (concat "\\(?:^\\|[[:space:]\"'`(]\\)\\("
          "\\(?:~\\|\\.\\{1,2\\}\\)?/[[:alnum:]._~+@-][[:alnum:]._/~+@-]*" ; /abs, ~/x, ./x
          "\\|[[:alnum:]_-][[:alnum:]._-]*/[[:alnum:]._/-]*\\.[[:alnum:]]+" ; dir/file.ext
          "\\|[[:alnum:]_-][[:alnum:]_-]*\\(?:\\.[[:alnum:]_-]+\\)*\\.[[:alpha:]][[:alnum:]]*" ; file.ext
          "\\)\\(?::\\([0-9]+\\)\\)?")
  "File paths (group 1, optional :LINE in group 2) `herdr-core-render-files' links.
On this host only existing files are linked; elsewhere only absolute paths."
  :type 'regexp
  :group 'herdr-core-render)

;; (herdr-core-image-regexp :: mixed)
(defcustom herdr-core-image-regexp "\\.\\(?:png\\|jpe?g\\|gif\\|svg\\|webp\\)\\'"
  "File names `herdr-core-render-images' shows as images."
  :type 'regexp
  :group 'herdr-core-render)

;; (herdr-core-image-max-width :: mixed)
(defcustom herdr-core-image-max-width 480
  "Widest an inline image is shown, in pixels."
  :type 'natnum
  :group 'herdr-core-render)

;; (herdr-core-render-remote-images :: mixed)
(defcustom herdr-core-render-remote-images 'click
  "Images on other machines: `click' fetches one when its button is pressed,
`inline' fetches each as the buffer renders (`hc exec --on M base64'), nil never."
  :type '(choice (const click) (const inline) (const :tag "Never" nil))
  :group 'herdr-core-render)

;; (herdr-core-find-file-function :: mixed)
(defcustom herdr-core-find-file-function #'find-file-other-window
  "Function of a local file name that opens it."
  :type 'function
  :group 'herdr-core-render)

;;; Launcher

;; (herdr-core-hc-run-launcher-args :: mixed)
(defconst herdr-core-hc-run-launcher-args
  '("run" "--bg" "--keep" "--outlive-parent" "--no-parent" "--json"
    "--name" "%n" "--cwd" "%d" herdr-core-launch-on-args
    "--label" "herdr.space=%s" "--label" "herdr.tab=%t" "--label" "session.title=%s · %t"
    "--" "%k")
  "`herdr-core-launcher-args' for plain hc (`herdr-core-launcher' \"hc\").")

;; (herdr-core-launcher :: mixed)
(defcustom herdr-core-launcher "hc"
  "The program `herdr-core-new-agent' runs: hc itself (`hc run ...'), or a
launcher script of your own.  Its arguments are `herdr-core-launcher-args'."
  :type 'string
  :group 'herdr-core-launcher)

;; (herdr-core-launcher-args :: mixed)
(defcustom herdr-core-launcher-args herdr-core-hc-run-launcher-args
  "Arguments of `herdr-core-launcher'.
In strings, %n is the agent's name, %d its directory, %k its kind
(harness), %m its machine, %s its space (the project), %t its tab
(the name) and %% a percent sign.  A symbol is a function of the spec
alist ((?n . NAME) ...) returning a string, a list of strings or nil;
`herdr-core-launch-on-args' gives --on MACHINE off this host.  The
default, `herdr-core-hc-run-launcher-args', is plain `hc run'; a
launcher script taking `run --name N --cwd D -- KIND' would use
\='(\"run\" \"--name\" \"%n\" \"--cwd\" \"%d\" \"--\" \"%k\")."
  :type '(repeat (choice string function))
  :group 'herdr-core-launcher)

;; (herdr-core-launch-function :: mixed)
(defcustom herdr-core-launch-function #'herdr-core-launch-command
  "Function of (SPEC CALLBACK) that starts an agent.
SPEC is an alist (name dir kind machine space tab); CALLBACK is called
with the new terminal's address, or nil when it failed."
  :type 'function
  :group 'herdr-core-launcher)

;; (herdr-core-default-agent-kind :: mixed)
(defcustom herdr-core-default-agent-kind "claude"
  "Default harness for `herdr-core-new-agent'."
  :type 'string
  :group 'herdr-core-launcher)

;; (herdr-core-agent-kinds :: mixed)
(defcustom herdr-core-agent-kinds '("claude" "codex" "pi" "opencode" "gemini")
  "Harnesses `herdr-core-new-agent' offers."
  :type '(repeat string)
  :group 'herdr-core-launcher)

;; (herdr-core-launch-directory-function :: mixed)
(defcustom herdr-core-launch-directory-function #'herdr-core-project-directory
  "Function of no arguments returning the directory a new agent starts in."
  :type 'function
  :group 'herdr-core-launcher)

;; (herdr-core-agent-name-function :: mixed)
(defcustom herdr-core-agent-name-function #'herdr-core-default-agent-name
  "Function of (DIRECTORY KIND) returning a new agent's base name."
  :type 'function
  :group 'herdr-core-launcher)

;; (herdr-core-attach-after-launch :: mixed)
(defcustom herdr-core-attach-after-launch t
  "Non-nil attaches to a new agent once it started."
  :type 'boolean
  :group 'herdr-core-launcher)

;; (herdr-core-after-launch-functions :: mixed)
(defcustom herdr-core-after-launch-functions nil
  "Functions called with a new agent's address and the launcher's output."
  :type 'hook
  :group 'herdr-core-launcher)

;;; Notify

;; (herdr-core-notify-statuses :: mixed)
(defcustom herdr-core-notify-statuses '("blocked" "done" "error")
  "Statuses an agent entering which `herdr-core-notify' reports."
  :type '(repeat string)
  :group 'herdr-core-notify)

;; (herdr-core-status-change-functions :: mixed)
(defcustom herdr-core-status-change-functions '(herdr-core-notify)
  "Functions run when an agent's status changes in the event stream.
Each is called with the agent alist, the old status and the new status.
An agent seen for the first time is not a change."
  :type 'hook
  :options '(herdr-core-notify)
  :group 'herdr-core-notify)

;; (herdr-core-notify-function :: mixed)
(defcustom herdr-core-notify-function #'herdr-core-system-notify
  "Function of (TITLE BODY ADDRESS) showing a notification.
The default is a desktop notification (terminal-notifier, osascript or
D-Bus), clicking which shows the agent; `message' is the quiet choice."
  :type '(choice (const :tag "Desktop" herdr-core-system-notify)
                 (const :tag "Echo area" herdr-core-message-notify)
                 function)
  :group 'herdr-core-notify)

;; (herdr-core-notify-when-visible :: mixed)
(defcustom herdr-core-notify-when-visible nil
  "Non-nil notifies even while the agent's buffer is selected in a focused frame."
  :type 'boolean
  :group 'herdr-core-notify)

;; (herdr-core-mode-line-statuses :: mixed)
(defcustom herdr-core-mode-line-statuses '("blocked")
  "Statuses the mode-line segment counts."
  :type '(repeat string)
  :group 'herdr-core-notify)

;; (herdr-core-mode-line-format :: mixed)
(defcustom herdr-core-mode-line-format " ● %d "
  "Format of the mode-line segment, given the count; nothing shows at zero."
  :type 'string
  :group 'herdr-core-notify)

;; (herdr-core-mode-line-function :: mixed)
(defcustom herdr-core-mode-line-function #'herdr-core-mode-line-segment
  "Function of no arguments returning the mode-line segment string."
  :type 'function
  :group 'herdr-core-notify)

;;; Faces

(defface herdr-core-status-blocked '((t :inherit warning))
  "Blocked agents (waiting for a person)." :group 'herdr-core-faces)
(defface herdr-core-status-error '((t :inherit warning))
  "Agents in error." :group 'herdr-core-faces)
(defface herdr-core-status-done '((t :inherit success))
  "Agents done with their turn." :group 'herdr-core-faces)
(defface herdr-core-status-working '((t :inherit default))
  "Working agents." :group 'herdr-core-faces)
(defface herdr-core-status-idle '((t :inherit shadow))
  "Idle agents." :group 'herdr-core-faces)
(defface herdr-core-status-unknown '((t :inherit shadow))
  "Terminals that report no status." :group 'herdr-core-faces)
(defface herdr-core-group-header '((t :inherit bold :extend t))
  "Group header lines in the agent list." :group 'herdr-core-faces)
(defface herdr-core-mode-line '((t :inherit warning))
  "The mode-line segment." :group 'herdr-core-faces)
(defface herdr-core-header-current '((t :inverse-video t))
  "The current agent in attach-buffer header lines." :group 'herdr-core-faces)
(defface herdr-core-link '((t :inherit link))
  "Links and files in read buffers." :group 'herdr-core-faces)

;;; Keys

;; (herdr-core--ghostel-pass :: (function (mixed mixed) mixed))
(defun herdr-core--ghostel-pass (key bind)
  "Add KEY to `ghostel-keymap-exceptions' (remove it when BIND is nil)."  (cl-check-type key mixed)
  (cl-check-type bind mixed)

  (when (boundp 'ghostel-keymap-exceptions)
    (if bind
        (unless (member key ghostel-keymap-exceptions)
          (setopt ghostel-keymap-exceptions (append ghostel-keymap-exceptions (list key))))
      (when (member key ghostel-keymap-exceptions)
        (setopt ghostel-keymap-exceptions (remove key ghostel-keymap-exceptions))))))

;; (herdr-core--bind-global :: (function (mixed mixed mixed) mixed))
(defun herdr-core--bind-global (key def bind)
  "Bind KEY to DEF globally and let it through Ghostel; unbind when BIND is nil."  (cl-check-type key mixed)
  (cl-check-type def mixed)
  (cl-check-type bind mixed)

  (when key
    (if bind
        (keymap-global-set key def)
      (when (equal (keymap-global-lookup key) def)
        (1value (keymap-global-unset key))))
    (herdr-core--ghostel-pass key bind)))

;; (herdr-core--bind-menu-key :: (function (mixed mixed) mixed))
(defun herdr-core--bind-menu-key (key bind)
  "Bind KEY to `herdr-core-menu' globally and in Ghostel, or unbind when BIND is nil."  (cl-check-type key mixed)
  (cl-check-type bind mixed)

  (herdr-core--bind-global key #'herdr-core-menu bind))

;; (herdr-core-menu-repeat-command :: mixed)
(defcustom herdr-core-menu-repeat-command #'herdr-core-agents
  "Command run by pressing `herdr-core-menu-key' again inside the menu.
`herdr-core-agents' opens the agent list; `herdr-core-toggle' opens or hides *herdr-core*."
  :type '(choice (const :tag "Open agent list" herdr-core-agents)
                 (const :tag "Open / hide *herdr-core*" herdr-core-toggle)
                 function)
  :group 'herdr-core-keys)

;; (herdr-core-menu-key :: mixed)
(defcustom herdr-core-menu-key nil
  "Global key for `herdr-core-menu', a `key-valid-p' string such as \"C-9\".
Bound as soon as it is set (independently of `herdr-core-mode'), and also
added to `ghostel-keymap-exceptions' so it reaches Emacs from terminal
buffers.  Pressing it again inside the menu runs `herdr-core-menu-repeat-command'."
  :type '(choice (const :tag "None" nil) (string :tag "Key"))
  :set (lambda (sym val)
         (herdr-core--bind-menu-key (and (boundp sym) (symbol-value sym)) nil)
         (set-default sym val)
         (herdr-core--bind-menu-key val t))
  :group 'herdr-core-keys)

;; (herdr-core-keymap-prefix :: mixed)
(defcustom herdr-core-keymap-prefix nil
  "Global prefix key for `herdr-core-command-map', such as \"C-c h\".
Bound as soon as it is set and let through Ghostel."
  :type '(choice (const :tag "None" nil) (string :tag "Key"))
  :set (lambda (sym val)
         (when (boundp 'herdr-core-command-map)
           (herdr-core--bind-global (and (boundp sym) (symbol-value sym)) herdr-core-command-map nil))
         (set-default sym val)
         (when (boundp 'herdr-core-command-map)
           (herdr-core--bind-global val herdr-core-command-map t)))
  :group 'herdr-core-keys)

;; (herdr-core-menu-suffixes :: mixed)
(defcustom herdr-core-menu-suffixes
  '(("l" "Agent list" herdr-core-agents)
    ("o" "Open *herdr-core* (hc picker)" herdr-core)
    ("q" "Hide *herdr-core*" herdr-core-hide)
    ("s" "Switch agent" herdr-core-switch-agent)
    ("a" "Attach agent in buffer" herdr-core-attach-agent)
    ("t" "Attach any terminal" herdr-core-attach-terminal)
    ("A" "Attach several side by side" herdr-core-attach-several)
    ("G" "Attach a group side by side" herdr-core-attach-group)
    ("w" "Watch agent" herdr-core-observe-agent)
    ("v" "Read agent screen" herdr-core-read-agent)
    ("SPC" "Last agent buffer" herdr-core-last-agent)
    ("]" "Next agent" herdr-core-next-agent)
    ("[" "Previous agent" herdr-core-previous-agent)
    ("." "Next needing attention" herdr-core-next-attention)
    ("M" "Switch machine" herdr-core-switch-machine)
    ("S" "Switch space" herdr-core-switch-space)
    ("T" "Switch tab" herdr-core-switch-tab)
    ("n" "New agent for project" herdr-core-new-agent)
    ("b" herdr-core--menu-blocked-description herdr-core-goto-blocked)
    ("r" "Send region" herdr-core-send-region)
    ("R" "Send region, even to a blocked agent" herdr-core-submit-region)
    ("k" "Send keys" herdr-core-send-keys)
    ("i" "Interrupt agent" herdr-core-interrupt-agent)
    ("p" "Put a file beside an agent" herdr-core-put-file)
    ("W" "Notify when an agent stops" herdr-core-wait-agent)
    ("e" "Rename agent (session title)" herdr-core-rename-agent)
    ("K" "Kill agent" herdr-core-kill-agent)
    ("m" herdr-core--menu-mode-description herdr-core-mode))
  "Entries of `herdr-core-menu': (KEY DESCRIPTION COMMAND).
DESCRIPTION is a string or a function returning one."
  :type '(repeat (list (string :tag "Key") (choice string function) (function :tag "Command")))
  :group 'herdr-core-keys)

;;; Internal state

;; (herdr-core--buffer-name :: mixed)
(defconst herdr-core--buffer-name "*herdr-core*")
;; (herdr-core--agents-buffer-name :: mixed)
(defconst herdr-core--agents-buffer-name "*herdr-core-agents*")

;; (herdr-core--terminals :: mixed)
(defvar herdr-core--terminals (make-hash-table :test 'equal)
  "hc terminal records by address (`t3', `orion/t1'), as hc reports them.
Call `herdr-core--terminals-changed' after writing it.")

;; (herdr-core--terminals-generation :: mixed)
(defvar herdr-core--terminals-generation 0
  "Bumped by `herdr-core--terminals-changed' at each write of `herdr-core--terminals'.")

;; (herdr-core--list-cache :: mixed)
(defvar herdr-core--list-cache nil
  "(KEY . AGENTS): `herdr-core-list's last result and the inputs it was made from.")


;; (herdr-core--snapshot-seen :: mixed)
(defvar herdr-core--snapshot-seen nil
  "Non-nil once the state is a whole snapshot (the stream's, or a poll).")

;; (herdr-core--process :: mixed)
(defvar herdr-core--process nil "The `hc events' process.")
;; (herdr-core--pending :: mixed)
(defvar herdr-core--pending "" "A partial line of the event stream.")
;; (herdr-core--pending-chunks :: mixed)
(defvar herdr-core--pending-chunks nil
  "Output received since `herdr-core--pending' that holds no newline, newest first.
A long line (a snapshot of many terminals) arrives in many reads; they are
joined once, when its newline arrives, not once per read.")
;; (herdr-core--refresh-timer :: mixed)
(defvar herdr-core--refresh-timer nil)
;; (herdr-core--reconnect-timer :: (or mixed nil))
(defvar herdr-core--reconnect-timer nil)
;; (herdr-core--poll-timer :: (or mixed nil))
(defvar herdr-core--poll-timer nil)
;; (herdr-core--error-notified :: (or bool nil))
(defvar herdr-core--error-notified nil)
;; (herdr-core--machines :: mixed)
(defvar herdr-core--machines nil "`hc machine ls' entries, or nil before the first.")

;; (herdr-core--agents :: mixed)
(defvar-local herdr-core--agents nil
  "Agents currently shown in the list buffer, sorted.")

;; (herdr-core--attached-address :: mixed)
(defvar-local herdr-core--attached-address nil
  "The hc address this buffer shows, or nil.")
(put 'herdr-core--attached-address 'permanent-local t)

;; (herdr-core--observing :: mixed)
(defvar-local herdr-core--observing nil
  "Non-nil when this attach buffer only watches.")
(put 'herdr-core--observing 'permanent-local t)

;; (herdr-core--read-stamp :: mixed)
(defvar-local herdr-core--read-stamp nil
  "The (status turn status_ms) a read buffer was last filled at.")

;; (herdr-core--read-follow :: mixed)
(defvar-local herdr-core--read-follow nil
  "Non-nil when this read buffer reads again on changes.")

;;; hc records -> agents

;; (herdr-core--status-record :: (function (mixed) mixed))
(defun herdr-core--status-record (record)
  "RECORD's 7501 status as an alist, or nil.  ls gives a word, events an object."  (cl-check-type record mixed)

  (let ((s (alist-get 'status record)))
    (cond ((stringp s) `((state . ,s)))
          ((consp s) s))))

;; (herdr-core--label :: (function (mixed mixed) mixed))
(defun herdr-core--label (record key)
  "RECORD's label KEY (a string), or nil."  (cl-check-type record mixed)
  (cl-check-type key mixed)

  (cdr (assoc-string key (alist-get 'labels record))))

;; (herdr-core--machine :: (function (mixed) mixed))
(defun herdr-core--machine (address)
  "The machine of ADDRESS, or \"local\"."  (cl-check-type address mixed)

  (if (string-match "\\`\\([^/]+\\)/" address) (match-string 1 address) "local"))

;; (herdr-core--agent :: (function (mixed) mixed))
(defun herdr-core--agent (record)
  "RECORD, an hc terminal, as an agent alist."  (cl-check-type record mixed)

  (let* ((status (herdr-core--status-record record))
         (address (alist-get 'address record))
         (argv (alist-get 'argv record)))
    `((address . ,address)
      (status . ,(or (alist-get 'state status) "unknown"))
      (blocked-kind . ,(alist-get 'kind status))
      (msg . ,(alist-get 'msg status))
      (name . ,(alist-get 'name record))
      (kind . ,(or (alist-get 'app status) (alist-get 'agent record)
                   (and argv (file-name-nondirectory (car argv)))))
      (session . ,(herdr-core--label record herdr-core-title-label))
      (space . ,(herdr-core--label record herdr-core-space-label))
      (tab . ,(herdr-core--label record herdr-core-tab-label))
      (labels . ,(alist-get 'labels record))
      (cwd . ,(alist-get 'cwd record))
      (state . ,(alist-get 'state record))
      (turn . ,(alist-get 'turn record))
      (machine . ,(herdr-core--machine address))
      (seq . ,(or (alist-get 'status_ms record) (alist-get 'created_ms record) 0)))))

;; (herdr-core--visible-p :: (function (mixed) mixed))
(defun herdr-core--visible-p (record)
  "Non-nil when RECORD is a terminal herdr-core shows."  (cl-check-type record mixed)

  (and (or (equal (alist-get 'state record) "live") herdr-core-show-finished)
       (or (not herdr-core-labelled-only) (herdr-core--label record herdr-core-space-label))
       (not (member (herdr-core--machine (alist-get 'address record)) herdr-core-hidden-machines))))

;; (herdr-core--priority :: (function (mixed) mixed))
(defun herdr-core--priority (agent)
  "AGENT's attention priority."  (cl-check-type agent mixed)

  (or (cdr (assoc (alist-get 'status agent) herdr-core-status-priority)) 9))

;; (herdr-core--increment-integer :: (function (int) int))
(defun herdr-core--increment-integer (number)
  "Return integer NUMBER plus one."  (cl-check-type number integer)

  (truncate (1+ number)))

;; (herdr-core-sort-by-attention :: (function (mixed mixed) mixed))
(defun herdr-core-sort-by-attention (a b)
  "Non-nil when A comes before B: attention, then most recent change, then address."  (cl-check-type a mixed)
  (cl-check-type b mixed)

  (let ((pa (herdr-core--priority a)) (pb (herdr-core--priority b)))
    (cond ((/= pa pb) (< pa pb))
          ((/= (alist-get 'seq a) (alist-get 'seq b))
           (> (alist-get 'seq a) (alist-get 'seq b)))
          (t (string< (alist-get 'address a) (alist-get 'address b))))))

;; (herdr-core-sort-by-recent :: (function (mixed mixed) mixed))
(defun herdr-core-sort-by-recent (a b)
  "Non-nil when A changed more recently than B."  (cl-check-type a mixed)
  (cl-check-type b mixed)

  (if (/= (alist-get 'seq a) (alist-get 'seq b))
      (> (alist-get 'seq a) (alist-get 'seq b))
    (string< (alist-get 'address a) (alist-get 'address b))))

;; (herdr-core-sort-by-name :: (function (mixed mixed) mixed))
(defun herdr-core-sort-by-name (a b)
  "Non-nil when A's display name sorts before B's."  (cl-check-type a mixed)
  (cl-check-type b mixed)

  (string-collate-lessp (herdr-core--agent-display-name a) (herdr-core--agent-display-name b)
                        nil t))

;; (herdr-core-sort-by-machine :: (function (mixed mixed) mixed))
(defun herdr-core-sort-by-machine (a b)
  "Non-nil when A's machine sorts before B's (this host first), then attention."  (cl-check-type a mixed)
  (cl-check-type b mixed)

  (let ((ma (alist-get 'machine a)) (mb (alist-get 'machine b)))
    (cond ((equal ma mb) (herdr-core-sort-by-attention a b))
          ((equal ma "local") t)
          ((equal mb "local") nil)
          (t (string< ma mb)))))

;; (herdr-core-sort-by-address :: (function (mixed mixed) mixed))
(defun herdr-core-sort-by-address (a b)
  "Non-nil when A's address sorts before B's."  (cl-check-type a mixed)
  (cl-check-type b mixed)

  (string< (alist-get 'address a) (alist-get 'address b)))

;; (herdr-core--sort-agents :: (function (mixed) mixed))
(defun herdr-core--sort-agents (agents)
  "Sort AGENTS by `herdr-core-sort-predicate'."  (cl-check-type agents mixed)

  (sort agents herdr-core-sort-predicate))

;; (herdr-core--terminals-changed :: (function () mixed))
(defun herdr-core--terminals-changed ()
  "Note a write of `herdr-core--terminals': `herdr-core-list' computes afresh."
  (setq herdr-core--terminals-generation (1+ herdr-core--terminals-generation)))

;; (herdr-core--list-key :: (function () mixed))
(defun herdr-core--list-key ()
  "Everything `herdr-core-list' depends on, compared with `eq'."
  (list herdr-core--terminals-generation herdr-core--terminals
        herdr-core-filter-functions herdr-core-sort-predicate herdr-core-status-priority
        herdr-core-show-finished herdr-core-labelled-only herdr-core-hidden-machines
        herdr-core-title-label herdr-core-space-label herdr-core-tab-label))

;; (herdr-core-list :: (function () mixed))
(defun herdr-core-list ()
  "The visible agents, sorted by `herdr-core-sort-predicate'.
Computed once per change of the terminals or of the options that shape the
list; each call returns a fresh list (of shared agent alists)."
  (let ((key (herdr-core--list-key)))
    (unless (and herdr-core--list-cache
                 (seq-every-p 'identity (seq-mapn 'eq key (car herdr-core--list-cache))))
      (let (agents)
        (maphash (lambda (_ r)
                   (when (herdr-core--visible-p r)
                     (let ((agent (herdr-core--agent r)))
                       (when (run-hook-with-args-until-failure 'herdr-core-filter-functions agent)
                         (push agent agents)))))
                 herdr-core--terminals)
        (setq herdr-core--list-cache (cons key (herdr-core--sort-agents agents)))))
    (copy-sequence (cdr herdr-core--list-cache))))

;; (herdr-core-count :: (function (mixed) mixed))
(defun herdr-core-count (statuses)
  "How many visible agents have one of STATUSES."  (cl-check-type statuses mixed)

  (seq-count (lambda (a) (member (alist-get 'status a) statuses)) (herdr-core-list)))

;; (herdr-core-blocked-count :: (function () mixed))
(defun herdr-core-blocked-count ()
  "How many visible agents are blocked (waiting for a person)."
  (herdr-core-count '("blocked")))

;; (herdr-core--find-agent :: (function (mixed) mixed))
(defun herdr-core--find-agent (address)
  "The agent at ADDRESS, or nil."  (cl-check-type address mixed)

  (when-let* ((record (and address (gethash address herdr-core--terminals))))
    (herdr-core--agent record)))

;;; Groups

;; (herdr-core-group-of :: (function (mixed (or mixed nil)) mixed))
(defun herdr-core-group-of (agent &optional by)
  "AGENT's group name under BY (default `herdr-core-group-by'), or nil."  (cl-check-type agent mixed)
  (cl-check-type by mixed)

  (let ((by (if by by herdr-core-group-by)))
    (pcase by
      ('nil nil)
      ((or 'machine 'space 'tab 'kind 'status)
       (or (alist-get by agent) (format "(no %s)" by)))
      ;; Elsa does not retain bindings created by pcase's pattern expander.
      ;; elsa-disable-next-line
      (`(label ,key) (or (cdr (assoc-string key (alist-get 'labels agent))) (format "(no %s)" key)))
      ;; elsa-disable-next-line
      ((pred functionp) (funcall by agent)))))

;; (herdr-core-groups :: (function (mixed (or mixed nil)) mixed))
(defun herdr-core-groups (agents &optional by)
  "AGENTS in groups under BY: a list of (GROUP . AGENTS), in `herdr-core-group-order'."  (cl-check-type agents mixed)
  (cl-check-type by mixed)

  (let (groups)
    ;; (var groups :: (or mixed nil))
    (dolist (a agents)
      (let* ((g (herdr-core-group-of a by))
             (cell (assoc g groups)))
        (if cell (setcdr cell (cons a (cdr cell)))
          (push (list g a) groups))))
    (let ((groups (herdr-core--finish-groups groups)))
      (if (eq herdr-core-group-order 'name)
          (sort groups (lambda (x y) (string< (or (car x) "") (or (car y) ""))))
        groups))))

;; (herdr-core--finish-groups :: (function (mixed) mixed))
(defun herdr-core--finish-groups (groups)
  "Return GROUPS with each group in original agent order."
  (cl-check-type groups mixed)

  (mapcar (lambda (cell) (cons (car cell) (nreverse (cdr cell))))
          (nreverse groups)))

;; (herdr-core--count-phrase :: (function (mixed) mixed))
(defun herdr-core--count-phrase (agents)
  "\"N agents, M blocked\" for AGENTS."  (cl-check-type agents mixed)

  (let ((n (length agents))
        (b (seq-count (lambda (a) (equal (alist-get 'status a) "blocked")) agents)))
    (concat (format "%d agent%s" n (if (= n 1) "" "s"))
            (if (> b 0) (format ", %d blocked" b) ""))))

;; (herdr-core-group-header :: (function (mixed mixed) mixed))
(defun herdr-core-group-header (group _agents)
  "Default group row text: GROUP, and its machine kind under machine grouping."  (cl-check-type group mixed)

  (if (eq herdr-core-group-by 'machine)
      (format "%s · %s" group (herdr-core--machine-kind-of group))
    (format "%s" group)))

;;; The event stream

;; (herdr-core--statuses :: (function () mixed))
(defun herdr-core--statuses ()
  "Address -> status of every visible terminal."
  (mapcar (lambda (a) (cons (alist-get 'address a) (alist-get 'status a))) (herdr-core-list)))

;; (herdr-core--reset :: (function (mixed) mixed))
(defun herdr-core--reset (terminals)
  "Replace every record with TERMINALS (a snapshot)."  (cl-check-type terminals mixed)

  (clrhash herdr-core--terminals)
  (dolist (r terminals)
    (puthash (alist-get 'address r) r herdr-core--terminals))
  (herdr-core--terminals-changed)
  (setq herdr-core--snapshot-seen t))

;; (herdr-core--update :: (function (mixed mixed) mixed))
(defun herdr-core--update (address fn)
  "Set ADDRESS's record to (FN RECORD) when there is one."  (cl-check-type address mixed)
  (cl-check-type fn mixed)

  (when-let* ((record (gethash address herdr-core--terminals)))
    (puthash address (funcall fn (copy-alist record)) herdr-core--terminals)
    (herdr-core--terminals-changed)))

;; (herdr-core--merge :: (function (mixed mixed (or mixed nil)) mixed))
(defun herdr-core--merge (record data &optional skip)
  "RECORD with DATA's keys set, but not those in SKIP."  (cl-check-type record mixed)
  (cl-check-type data mixed)
  (cl-check-type skip mixed)

  (dolist (cell data record)
    (unless (memq (car cell) skip)
      (setf (alist-get (car cell) record) (cdr cell)))))

;; (herdr-core--machine-names-cache :: mixed)
(defvar herdr-core--machine-names-cache nil
  "Alist of machine name -> `hc machine ls' entry.")

;; (herdr-core--apply-event :: (function (mixed) mixed))
(defun herdr-core--apply-event (params)
  "Apply one hc event's PARAMS (type, terminal, data)."  (cl-check-type params mixed)

  (let ((type (alist-get 'type params))
        (address (alist-get 'terminal params))
        (data (alist-get 'data params)))
    (when address
      (pcase type
        ("created" (puthash address data herdr-core--terminals)
         (herdr-core--terminals-changed)
         (unless (or (equal (herdr-core--machine address) "local")
                     (assoc (herdr-core--machine address) herdr-core--machine-names-cache))
           (herdr-core--refresh-machines)))
        ("removed" (1value (remhash address herdr-core--terminals))
         (herdr-core--terminals-changed))
        ("status" (herdr-core--update address (lambda (r) (herdr-core--merge r data '(address state)))))
        ("finished" (herdr-core--update
                     address (lambda (r) (herdr-core--merge (herdr-core--merge r '((state . "finished")))
                                                            data '(address state)))))
        ;; The foreground process (its own name, argv, cwd, pid) is the record's
        ;; `foreground', not the terminal's: merged flat, its name replaced the
        ;; terminal's --name.
        ("foreground" (herdr-core--update address (lambda (r) (setf (alist-get 'foreground r) data) r)))
        ;; turn (its state is the turn's, not the terminal's), labels, keep, ...
        (_ (herdr-core--update address (lambda (r) (herdr-core--merge r data '(state address)))))))))

;; (herdr-core--run-status-changes :: (function (mixed) mixed))
(defun herdr-core--run-status-changes (before)
  "Run `herdr-core-status-change-functions' for agents whose status left BEFORE's."  (cl-check-type before mixed)

  (when before
    (let ((was (make-hash-table :test #'equal :size (length before))))
      (dolist (cell before) (puthash (car cell) cell was))
      (dolist (agent (herdr-core-list))
        (1value
         (when-let* ((cell (gethash (alist-get 'address agent) was)))
           (unless (equal (cdr cell) (alist-get 'status agent))
             (1value (run-hook-with-args 'herdr-core-status-change-functions
                                         agent (cdr cell) (alist-get 'status agent))))))))))

;; (herdr-core--shown-agent :: (function (mixed) mixed))
(defun herdr-core--shown-agent (address)
  "The agent `herdr-core-list' shows for ADDRESS, or nil when it lists none."  (cl-check-type address mixed)

  (when-let* ((record (and address (gethash address herdr-core--terminals)))
              (_visible (herdr-core--visible-p record))
              (agent (herdr-core--agent record))
              (_accepted (run-hook-with-args-until-failure 'herdr-core-filter-functions agent)))
    agent))

;; (herdr-core--apply-one :: (function (mixed) mixed))
(defun herdr-core--apply-one (params)
  "Apply PARAMS, an event of one terminal, and run its status change.
An event touches one record, so only that terminal's status is compared:
the cost of an event does not grow with the number of terminals."  (cl-check-type params mixed)

  (let* ((address (alist-get 'terminal params))
         (was (and herdr-core--snapshot-seen (herdr-core--shown-agent address))))
    (herdr-core--apply-event params)
    (1value
     (when-let* ((was)
                 (agent (herdr-core--shown-agent address))
                 (_changed (not (equal (alist-get 'status was) (alist-get 'status agent)))))
       (1value (run-hook-with-args 'herdr-core-status-change-functions
                                   agent (alist-get 'status was) (alist-get 'status agent)))))))

;; (herdr-core-apply :: (function (mixed) mixed))
(defun herdr-core-apply (message)
  "Apply one parsed line MESSAGE of `hc events --json'.
Runs `herdr-core-status-change-functions' for each agent whose status changed."  (cl-check-type message mixed)

  (let ((method (alist-get 'method message))
        (params (alist-get 'params message)))
    (cond
     ((and (null method) (assq 'terminals message))
      (1value (herdr-core--apply-snapshot (alist-get 'terminals message)))
      (herdr-core--stop-poll))
     ((equal method "missed") (1value (herdr-core--apply-snapshot (alist-get 'terminals params))))
     ((equal method "event") (1value (herdr-core--apply-one params)))
     ;; A machine left (its terminals' removed events follow).
     ((assq 'removed message) (herdr-core--refresh-machines)))
    (1value (run-hook-with-args 'herdr-core-event-functions message))))

;; (herdr-core--apply-snapshot :: (function (mixed) mixed))
(defun herdr-core--apply-snapshot (terminals)
  "Replace every record with TERMINALS and run the status changes it brings."  (cl-check-type terminals mixed)

  (let ((before (and herdr-core--snapshot-seen (herdr-core--statuses))))
    (herdr-core--reset terminals)
    (herdr-core--run-status-changes before)))

;; (herdr-core--parse :: (function (mixed) mixed))
(defun herdr-core--parse (line)
  "LINE as an alist, or nil when it is not a JSON object."  (cl-check-type line mixed)

  (condition-case nil
      (let ((v (json-parse-string line :object-type 'alist :array-type 'list
                                  :null-object nil :false-object nil)))
        (and (consp v) v))
    (error nil)))

;; (herdr-core--filter :: (function (mixed mixed) mixed))
(defun herdr-core--filter (_process output)
  "Apply each whole line of OUTPUT, keeping a partial line for later."  (cl-check-type output mixed)

  ;; (var herdr-core--error-notified :: (or bool nil))

  (if (not (string-search "\n" output))
      (push output herdr-core--pending-chunks)
    (let ((lines (split-string
                  (apply #'concat herdr-core--pending
                         (nreverse (cons output herdr-core--pending-chunks)))
                  "\n")))
      (setq herdr-core--pending (car (last lines))
            herdr-core--pending-chunks nil)
      (dolist (line (butlast lines))
        (when-let* ((message (herdr-core--parse line)))
          (herdr-core-apply message)))
      (herdr-core--schedule-refresh)))
  (when herdr-core--error-notified
    (setq herdr-core--error-notified nil)
    (message "herdr-core: hc reachable again")))

;; (herdr-core--wanted-p :: (function () mixed))
(defun herdr-core--wanted-p ()
  "Non-nil while something shows the state: the mode or the list buffer."
  (or (bound-and-true-p herdr-core-mode) (get-buffer herdr-core--agents-buffer-name)))

;; (herdr-core--sentinel :: (function (mixed mixed) mixed))
(defun herdr-core--sentinel (process _event)
  "Start the stream again later when PROCESS ends and it is still wanted."  (cl-check-type process mixed)

  ;; (var herdr-core--snapshot-seen :: (or bool nil))
  ;; (var herdr-core--reconnect-timer :: (or mixed nil))

  (when (and (eq process herdr-core--process) (not (process-live-p process)))
    (setq herdr-core--process nil herdr-core--snapshot-seen nil)
    (unless herdr-core--error-notified
      (setq herdr-core--error-notified t)
      (message "herdr-core: hc events ended, will keep trying"))
    (when (and (eq herdr-core-refresh-policy 'events+poll) (herdr-core--wanted-p))
      (herdr-core--start-poll))
    (when (and (herdr-core--wanted-p) (not herdr-core--reconnect-timer))
      (setq herdr-core--reconnect-timer
            (run-at-time herdr-core-reconnect-delay nil
                         (lambda ()
                           (setq herdr-core--reconnect-timer nil)
                           (when (herdr-core--wanted-p) (herdr-core-start))))))))

;; (herdr-core--event-filter-function :: mixed)
(defconst herdr-core--event-filter-function #'herdr-core--filter)
;; (herdr-core--event-sentinel-function :: mixed)
(defconst herdr-core--event-sentinel-function #'herdr-core--sentinel)

;; (herdr-core--command :: (function (&rest mixed) mixed))
(defun herdr-core--command (&rest args)
  "The hc command line for ARGS."  (cl-check-type args mixed)

  (append (list herdr-core-executable) herdr-core-executable-args args))

;; (herdr-core--environment :: (function () mixed))
(defun herdr-core--environment ()
  "`process-environment' for hc processes."
  (append herdr-core-process-environment process-environment))

;; (herdr-core-start :: (function () mixed))
(defun herdr-core-start ()
  "Start following hc (the stream, or polling), unless it is already followed."
  (if (eq herdr-core-refresh-policy 'poll)
      (herdr-core--start-poll)
    (unless (process-live-p herdr-core--process)
      (setq herdr-core--pending "" herdr-core--pending-chunks nil)
      (let ((process-environment (herdr-core--environment)))
        (setq herdr-core--process
              (make-process
               :name "herdr-core-events"
               :command (herdr-core--command "events" "--json")
               :connection-type 'pipe
               :coding 'utf-8
               :noquery t
               :stderr (get-buffer-create " *herdr-core-events-stderr*")
               :filter herdr-core--event-filter-function
               :sentinel herdr-core--event-sentinel-function)))))
  (unless herdr-core--machines (herdr-core--refresh-machines)))

;; (herdr-core-stop :: (function () mixed))
(defun herdr-core-stop ()
  "Stop following hc."
  ;; (var herdr-core--reconnect-timer :: (or mixed nil))
  (when herdr-core--reconnect-timer
    (cancel-timer herdr-core--reconnect-timer)
    (setq herdr-core--reconnect-timer nil))
  (herdr-core--stop-poll)
  (let ((process herdr-core--process))
    (setq herdr-core--process nil herdr-core--snapshot-seen nil)
    (when (process-live-p process) (delete-process process))))

;; (herdr-core-reconnect :: (function () mixed))
(defun herdr-core-reconnect ()
  "Start the event stream again (a fresh snapshot)."
  (interactive)
  (herdr-core-stop)
  (herdr-core-start))

;;; Polling

;; (herdr-core--stop-poll :: (function () mixed))
(defun herdr-core--stop-poll ()
  "Stop polling."
  ;; (var herdr-core--poll-timer :: (or mixed nil))
  (when herdr-core--poll-timer
    (cancel-timer herdr-core--poll-timer)
    (setq herdr-core--poll-timer nil)))

;; (herdr-core--start-poll :: (function () mixed))
(defun herdr-core--start-poll ()
  "Poll `hc ls' now and every `herdr-core-poll-interval' seconds."
  (unless herdr-core--poll-timer
    (setq herdr-core--poll-timer
          (run-at-time 0 herdr-core-poll-interval #'herdr-core-poll))))

;; (herdr-core-poll :: (function () mixed))
(defun herdr-core-poll ()
  "Replace the state with `hc ls' (and `hc get') once; nil when hc is down."
  (interactive)
  (when-let* ((terminals (herdr-core--fetch-ls t)))
    (let ((before (and herdr-core--snapshot-seen (herdr-core--statuses))))
      (herdr-core--reset (if (eq terminals 'empty) nil terminals))
      (herdr-core--run-status-changes before)
      (herdr-core--schedule-refresh)
      t)))

;;; Calling hc

;; (herdr-core--call-sync :: (function (&rest mixed) mixed))
(defun herdr-core--call-sync (&rest args)
  "Run hc with ARGS; a cons (EXIT-CODE . OUTPUT), EXIT-CODE nil when hc cannot run."  (cl-check-type args mixed)

  (with-temp-buffer
    (let* ((coding-system-for-read 'utf-8)
           (process-environment (herdr-core--environment))
           (command (apply 'herdr-core--command args))
           (code (condition-case nil
                     (apply 'call-process (car command) nil (list t nil) nil (cdr command))
                  (error nil))))
      (cons code (buffer-string)))))

;; (herdr-core--call-json-sync :: (function (&rest mixed) mixed))
(defun herdr-core--call-json-sync (&rest args)
  "Run hc with ARGS, return its parsed JSON object or nil."  (cl-check-type args mixed)

  (let ((got (apply #'herdr-core--call-sync args)))
    (and (eql (car got) 0) (herdr-core--parse (string-trim (cdr got))))))

;; (herdr-core--run :: (function (mixed mixed mixed) mixed))
(defun herdr-core--run (program args on-done)
  "Run PROGRAM with ARGS; call ON-DONE with its exit code and output."  (cl-check-type program mixed)
  (cl-check-type args mixed)
  (cl-check-type on-done mixed)

  (let ((buffer (generate-new-buffer " *herdr-core-run*"))
        (process-environment (herdr-core--environment)))
    (make-process
     :name "herdr-core-run"
     :buffer buffer
     :command (cons program args)
     :connection-type 'pipe
     :coding 'utf-8
     :noquery t
     :sentinel (lambda (process _event)
                 (unless (process-live-p process)
                   (let ((out (with-current-buffer buffer (buffer-string))))
                     (1value (kill-buffer buffer))
                     (funcall on-done (process-exit-status process) out)))))))

;; (herdr-core--hc :: (function (mixed mixed) mixed))
(defun herdr-core--hc (args on-done)
  "Run hc with ARGS asynchronously; call ON-DONE with its exit code and output."  (cl-check-type args mixed)
  (cl-check-type on-done mixed)

  (let ((command (apply #'herdr-core--command args)))
    (herdr-core--run (car command) (cdr command) on-done)))

;; (herdr-core--start-server :: (function () mixed))
(defun herdr-core--start-server ()
  "Start this host's hc core and wait until it answers."
  (message "herdr-core: starting hc core...")
  (herdr-core--call-sync "server" "start" "--json")
  (or (herdr-core--call-json-sync "ls" "--json")
      (user-error "herdr-core: hc core did not come up")))

;; (herdr-core--fetch-ls :: (function ((or mixed nil)) mixed))
(defun herdr-core--fetch-ls (&optional quiet)
  "The terminals of `hc ls --json', each completed by `hc get --json'.
Offers to start the hc core when it is down (`herdr-core-start-core'); with
QUIET, returns nil instead, and `empty' for no terminals."  (cl-check-type quiet mixed)

  (let ((ls (or (herdr-core--call-json-sync "ls" "--json")
                (cond (quiet nil)
                      ((or (eq herdr-core-start-core 'always)
                           (and (eq herdr-core-start-core 'ask)
                                (y-or-n-p "The hc core is not running.  Start it? ")))
                       (herdr-core--start-server))
                      (t (user-error "hc core not running"))))))
    (when ls
      (or (mapcar (lambda (summary)
                    (or (and (or (not quiet) herdr-core-poll-details)
                             (herdr-core--call-json-sync "get" "--json" (alist-get 'address summary)))
                        summary))
                  (alist-get 'terminals ls))
          (and quiet 'empty)))))

;; (herdr-core--fetch-agents-sync :: (function () mixed))
(defun herdr-core--fetch-agents-sync ()
  "The visible agents, sorted: from the event stream when it is up (waiting
briefly for its snapshot), else from `hc ls'."
  (herdr-core-start)
  (let ((deadline (+ (float-time) herdr-core-snapshot-timeout)))
    (while (and (not herdr-core--snapshot-seen) (process-live-p herdr-core--process)
                (< (float-time) deadline))
      (accept-process-output herdr-core--process 0.05)))
  (unless herdr-core--snapshot-seen
    (herdr-core--reset (herdr-core--fetch-ls))
    ;; Not the stream's snapshot: the stream still resets it when it arrives.
    (unless (eq herdr-core-refresh-policy 'poll)
      (setq herdr-core--snapshot-seen nil)))
  (herdr-core-list))

;;; Machines

;; (herdr-core--set-machines :: (function (mixed) mixed))
(defun herdr-core--set-machines (machines)
  "Remember MACHINES, `hc machine ls' entries."  (cl-check-type machines mixed)

  (setq herdr-core--machines (or machines 'none)
        herdr-core--machine-names-cache
        (mapcar (lambda (m) (cons (alist-get 'name m) m)) machines)))

;; (herdr-core--refresh-machines :: (function () mixed))
(defun herdr-core--refresh-machines ()
  "Ask `hc machine ls' again, in the background."
  (unless (eq herdr-core--machines 'pending)
    (let ((was herdr-core--machines))
      (setq herdr-core--machines 'pending)
      (condition-case nil
          (herdr-core--hc '("machine" "ls" "--json")
                          (lambda (code out)
                            (if (zerop code)
                                (herdr-core--set-machines
                                 (alist-get 'machines (herdr-core--parse (string-trim out))))
                              (setq herdr-core--machines was))))
        (error (setq herdr-core--machines nil))))))

;; (herdr-core-machine-kind :: (function (mixed mixed) mixed))
(defun herdr-core-machine-kind (name record)
  "The kind of machine NAME (its `hc machine ls' RECORD or nil):
local, pod (`herdr-core-pod-machine-regexp'), command (--via) or ssh."  (cl-check-type name mixed)
  (cl-check-type record mixed)

  (if (equal name "local")
      "local"
    (if (string-match-p herdr-core-pod-machine-regexp name)
        (1value "pod")
      (if (and record (alist-get 'via record)) "command" "ssh"))))

;; (herdr-core--machine-kind-of :: (function (mixed) mixed))
(defun herdr-core--machine-kind-of (name)
  "The kind of machine NAME."  (cl-check-type name mixed)

  (funcall herdr-core-machine-kind-function name (cdr (assoc name herdr-core--machine-names-cache))))

;; (herdr-core-machines :: (function () mixed))
(defun herdr-core-machines ()
  "Every machine: this host, those `hc machine ls' lists, those agents are on.
Each an alist (name kind state agents)."
  (let* ((agents (herdr-core-list))
         (names (delete-dups (append '("local") (mapcar #'car herdr-core--machine-names-cache)
                                     (mapcar (lambda (a) (alist-get 'machine a)) agents)))))
    (mapcar (lambda (name)
              (let ((record (cdr (assoc name herdr-core--machine-names-cache))))
                `((name . ,name)
                  (kind . ,(herdr-core--machine-kind-of name))
                  (state . ,(if (equal name "local") "connected"
                              (or (alist-get 'state record) "connected")))
                  (agents . ,(seq-filter (lambda (a) (equal (alist-get 'machine a) name)) agents)))))
            (seq-remove (lambda (n) (member n herdr-core-hidden-machines)) names))))

;;; Names

;; (herdr-core--project-name :: (function (mixed) mixed))
(defun herdr-core--project-name (dir)
  "DIR's project.el name, else its directory name."  (cl-check-type dir mixed)

  (or (let ((default-directory dir))
        (when-let* ((proj (project-current nil)))
          (project-name proj)))
      (file-name-nondirectory (directory-file-name dir))))

;; (herdr-core-default-name :: (function (mixed) mixed))
(defun herdr-core-default-name (agent)
  "AGENT's first non-empty `herdr-core-name-sources'."  (cl-check-type agent mixed)

  (seq-find (lambda (s) (and (stringp s) (not (string-empty-p s))))
            (append (mapcar (lambda (src)
                              (if (stringp src)
                                  (cdr (assoc-string src (alist-get 'labels agent)))
                                (alist-get src agent)))
                            herdr-core-name-sources)
                    (list (alist-get 'address agent)))))

;; (herdr-core--agent-display-name :: (function (mixed) mixed))
(defun herdr-core--agent-display-name (agent)
  "AGENT's display name (`herdr-core-name-function')."  (cl-check-type agent mixed)

  (funcall herdr-core-name-function agent))

;; (herdr-core-title :: (function (mixed) mixed))
(defun herdr-core-title (address)
  "The session name of the terminal at ADDRESS: its `herdr-core-title-label'
\(the session-naming layer's projection), else ADDRESS."  (cl-check-type address mixed)

  (or (when-let* ((record (gethash address herdr-core--terminals)))
        (herdr-core--label record herdr-core-title-label))
      address))

;; (herdr-core-default-buffer-name :: (function (mixed mixed) mixed))
(defun herdr-core-default-buffer-name (kind title)
  "`*hc: TITLE*' (KIND nil), `*hc observe: TITLE*' or `*hc read: TITLE*'."  (cl-check-type kind mixed)
  (cl-check-type title mixed)

  (format "*hc%s: %s*" (if kind (concat " " kind) "") title))

;; (herdr-core--base-buffer-name :: (function (mixed mixed) mixed))
(defun herdr-core--base-buffer-name (address kind)
  "The base buffer name for ADDRESS and KIND."  (cl-check-type address mixed)
  (cl-check-type kind mixed)

  (funcall herdr-core-buffer-name-function kind (herdr-core-title address)))

;; (herdr-core-buffer-name :: (function (mixed (or mixed nil)) mixed))
(defun herdr-core-buffer-name (address &optional kind)
  "The buffer name for ADDRESS (KIND: nil, \"observe\" or \"read\").
`*hc: TITLE*', as the session-naming layer's emacs_buffer projection; a
name another address's buffer holds gets a <N> suffix."  (cl-check-type address mixed)
  (cl-check-type kind mixed)

  (let* ((name (herdr-core--base-buffer-name address kind))
         (taken (lambda (b) (and b (not (member (buffer-local-value 'herdr-core--attached-address b)
                                                (list nil address)))))))
    (if (not (funcall taken (get-buffer name)))
        name
      (let ((n 2) candidate)
        ;; (var n :: number)
        (while (funcall taken (get-buffer (setq candidate (format "%s<%d>" name n))))
        (setq n (herdr-core--increment-integer n)))
        candidate))))

;;; Picking

;; (herdr-core-format-candidate :: (function (mixed) mixed))
(defun herdr-core-format-candidate (agent)
  "Format AGENT as \"[status] session (kind) · machine · cwd · address\"."  (cl-check-type agent mixed)

  (let ((kind (alist-get 'kind agent))
        (blocked (alist-get 'blocked-kind agent))
        (cwd (alist-get 'cwd agent)))
    (string-join
     (delq nil (list (format "[%s%s] %s%s" (alist-get 'status agent)
                             (if blocked (concat ":" blocked) "")
                             (herdr-core--agent-display-name agent)
                             (if kind (format " (%s)" kind) ""))
                     (alist-get 'machine agent)
                     (and cwd (abbreviate-file-name cwd))
                     (alist-get 'address agent)))
     " · ")))

;; (herdr-core--format-candidate :: (function (mixed) mixed))
(defun herdr-core--format-candidate (agent)
  "AGENT's picker candidate (`herdr-core-candidate-function')."  (cl-check-type agent mixed)

  (funcall herdr-core-candidate-function agent))

;; (herdr-core--picker-group-by :: (function () mixed))
(defun herdr-core--picker-group-by ()
  "What the picker groups by."
  (if (eq herdr-core-picker-group-by 'list) herdr-core-group-by herdr-core-picker-group-by))

;; (herdr-core--completing-read :: (function (mixed mixed (or mixed nil) (or mixed nil)) mixed))
(defun herdr-core--completing-read (prompt candidates &optional group-fn require-match)
  "Read one of CANDIDATES (an alist keyed by string) with PROMPT, in their order.
GROUP-FN is a function of a candidate string returning its group.  With
REQUIRE-MATCH, only a candidate."  (cl-check-type prompt mixed)
  (cl-check-type candidates mixed)
  (cl-check-type group-fn mixed)
  (cl-check-type require-match mixed)

  (funcall herdr-core-completing-read-function prompt
           (lambda (string pred action)
             (if (eq action 'metadata)
                 `(metadata (display-sort-function . identity)
                            (cycle-sort-function . identity)
                            ,@(and group-fn
                                   `((group-function
                                      . ,(lambda (cand transform)
                                           (if transform cand (funcall group-fn cand)))))))
               (complete-with-action action candidates string pred)))
           nil require-match))

;; (herdr-core--pick-from :: (function (mixed mixed) mixed))
(defun herdr-core--pick-from (agents prompt)
  "Pick one of AGENTS with PROMPT; its alist."  (cl-check-type agents mixed)
  (cl-check-type prompt mixed)

  (unless agents
    (user-error "No hc agents"))
  (let* ((by (herdr-core--picker-group-by))
         (candidates (mapcar (lambda (a) (cons (herdr-core--format-candidate a) a))
                             (if by (apply #'append (mapcar #'cdr (herdr-core-groups agents by)))
                               agents)))
         (group-fn (and by (lambda (c) (herdr-core-group-of (cdr (assoc c candidates)) by)))))
    (cdr (assoc (herdr-core--completing-read prompt candidates group-fn t) candidates))))

;; (herdr-core--pick-agent :: (function ((or mixed nil)) mixed))
(defun herdr-core--pick-agent (&optional prompt)
  "Pick an agent via `completing-read', return its alist."  (cl-check-type prompt mixed)

  (herdr-core--pick-from (herdr-core--fetch-agents-sync) (or prompt "Agent: ")))

;;; Terminal buffers

;; (herdr-core--buffer-process :: (function (mixed) mixed))
(defun herdr-core--buffer-process (buffer)
  "BUFFER's terminal process: Ghostel's, else the buffer's own."  (cl-check-type buffer mixed)

  (or (and (boundp 'ghostel--process) (buffer-local-value 'ghostel--process buffer))
      (get-buffer-process buffer)))

;; (herdr-core--buffer-live-p :: (function (mixed) mixed))
(defun herdr-core--buffer-live-p (buffer)
  "Non-nil when BUFFER is live with a live terminal process."  (cl-check-type buffer mixed)

  (and (buffer-live-p buffer) (process-live-p (herdr-core--buffer-process buffer))))

;; (herdr-core--display-action :: (function (mixed) mixed))
(defun herdr-core--display-action (context)
  "The `display-buffer' action for CONTEXT (`herdr-core-display-actions')."  (cl-check-type context mixed)

  (alist-get context herdr-core-display-actions))

;; (herdr-core-terminal :: (function (mixed mixed mixed (or mixed nil)) mixed))
(defun herdr-core-terminal (name program args &optional action)
  "Run PROGRAM with ARGS in a new terminal buffer NAME (Ghostel, else term).
Displays it with `display-buffer' ACTION (same window by default) first,
so the terminal starts at its window's size."  (cl-check-type name mixed)
  (cl-check-type program mixed)
  (cl-check-type args mixed)
  (cl-check-type action mixed)

  (let ((buffer (generate-new-buffer name))
        (action (or action '((display-buffer-same-window)))))
    (if (require 'ghostel nil t)
        (progn
          (with-current-buffer buffer
            (1value (ghostel-mode))
            ;; A side-by-side popup halves the PTY width.
            (1value (setq-local split-width-threshold nil)))
          (pop-to-buffer buffer action)
          (ghostel-exec buffer program args `((kind . herdr) (command . ,(cons program args)))))
      (require 'term)
      (pop-to-buffer buffer action)
      (with-current-buffer buffer
        (1value (term-mode))
        (term-exec buffer name program nil args)
        (1value (term-char-mode))))
    buffer))

;;;###autoload
;; (herdr-core :: (function () mixed))
(defun herdr-core ()
  "Pop to *herdr-core*: hc's own terminal picker, started if needed."
  (interactive)
  (let ((buffer (get-buffer herdr-core--buffer-name)))
    (if (herdr-core--buffer-live-p buffer)
        (pop-to-buffer buffer (herdr-core--display-action 'picker))
      (when buffer (kill-buffer buffer))
      (let ((command (herdr-core--command)))
        (funcall herdr-core-terminal-function herdr-core--buffer-name (car command) (cdr command)
                 (herdr-core--display-action 'picker))))))

;;;###autoload
;; (herdr-core-hide :: (function () mixed))
(defun herdr-core-hide ()
  "Hide the *herdr-core* window, restoring what it displaced."
  (interactive)
  (if-let* ((win (get-buffer-window herdr-core--buffer-name)))
      (quit-restore-window win 'bury)
    (user-error "*herdr-core* is not displayed")))

;;;###autoload
;; (herdr-core-toggle :: (function () mixed))
(defun herdr-core-toggle ()
  "Pop to *herdr-core*, or hide it when its window is already selected."
  (interactive)
  (if (eq (current-buffer) (get-buffer herdr-core--buffer-name))
      (herdr-core-hide)
    (herdr-core)))

;;; Attach buffer header line

;; (herdr-core--status-face :: (function (mixed) mixed))
(defun herdr-core--status-face (status)
  "Face for an agent STATUS string."  (cl-check-type status mixed)

  (let ((face (intern (format "herdr-core-status-%s" status))))
    (if (facep face) face 'herdr-core-status-unknown)))

;; (herdr-core--glyph :: (function (mixed) mixed))
(defun herdr-core--glyph (status)
  "STATUS's glyph."  (cl-check-type status mixed)

  (or (cdr (assoc status herdr-core-status-glyphs)) "?"))

;; (herdr-core-header-label :: (function (mixed) mixed))
(defun herdr-core-header-label (agent)
  "Short label for AGENT: status glyph and its truncated herdr.tab (what it
is doing; titles share their space prefix), else its display name."  (cl-check-type agent mixed)

  (format " %s %s "
          (herdr-core--glyph (alist-get 'status agent))
          (truncate-string-to-width (or (alist-get 'tab agent) (herdr-core--agent-display-name agent))
                                    herdr-core-header-label-width nil nil "…")))

;; (herdr-core--header-click-command :: (function (mixed) mixed))
(defun herdr-core--header-click-command (agent)
  "Command switching to AGENT in the clicked window."  (cl-check-type agent mixed)

  (lambda (event)
    (interactive "e")
    (select-window (posn-window (event-start event)))
    (herdr-core--attach-agent agent)))

;; (herdr-core--header-segment :: (function (mixed mixed) string))
(defun herdr-core--header-segment (agent current)
  "Clickable header-line segment for AGENT; the CURRENT address is highlighted."  (cl-check-type agent mixed)
  (cl-check-type current mixed)

  (let ((map (make-sparse-keymap))
        (status (alist-get 'status agent)))
    (define-key (1value map) [header-line mouse-1] (herdr-core--header-click-command agent))
    (propertize (funcall herdr-core-header-label-function agent)
                'face (if (equal (alist-get 'address agent) current)
                          `(herdr-core-header-current ,(herdr-core--status-face status))
                        (herdr-core--status-face status))
                ;; A fresh list per segment: adjacent text sharing an `eq'
                ;; mouse-face highlights as one block.
                'mouse-face (list 'highlight)
                'help-echo (herdr-core--format-candidate agent)
                'pointer 'hand
                'local-map map)))

;; (herdr-core--header-overflow :: (function (mixed) mixed))
(defun herdr-core--header-overflow (dropped)
  "Header-line \"+N\" marker for DROPPED hidden agents.
Clicking it opens the agent list."  (cl-check-type dropped mixed)

  (let ((map (make-sparse-keymap)))
    (1value (define-key (1value map) [header-line mouse-1]
                        (lambda (event)
                          (interactive "e")
                          (select-window (posn-window (event-start event)))
                          (herdr-core-agents))))
    (propertize (format " +%d" dropped)
                'face 'shadow
                'mouse-face (list 'highlight)
                'help-echo (format "%d more agents; click for the agent list" dropped)
                'pointer 'hand
                'local-map (1value map))))

;; (herdr-core--header-line :: (function () mixed))
(defun herdr-core--header-line ()
  "Header-line string: as many agents as fit the window, then a \"+N\" marker."
  (let ((width (window-width)) (row "") (dropped 0))
    ;; (var dropped :: number)
    (dolist (agent (herdr-core-list))
      (let ((seg (herdr-core--header-segment agent herdr-core--attached-address)))
        ;; (var seg :: string)
        (cond
         ((string-empty-p row) (setq row seg))
         ;; Keep 4 columns free for the overflow marker.
         ((<= (+ (string-width row) 1 (string-width seg) 4) width)
          (setq row (concat row " " seg)))
         (t (setq dropped (herdr-core--increment-integer dropped))))))
    (if (> dropped 0)
        (concat row (herdr-core--header-overflow dropped))
      row)))

;; (herdr-core--header-line-format :: mixed)
(defvar herdr-core--header-line-format '(:eval (herdr-core--header-line))
  "Value installed as `header-line-format' in attach buffers.")

;;; Attach (one buffer per agent)

;; (herdr-core--read-buffer-p :: (function (mixed) mixed))
(defun herdr-core--read-buffer-p (buf)
  "Non-nil when BUF is a read buffer."  (cl-check-type buf mixed)

  (eq (buffer-local-value 'major-mode buf) 'herdr-core-read-mode))

;; (herdr-core--find-attach-buffer :: (function (mixed (or mixed nil)) mixed))
(defun herdr-core--find-attach-buffer (address &optional observe)
  "Live buffer attached to ADDRESS (watching only with OBSERVE), or nil.
Dead ones are killed."  (cl-check-type address mixed)
  (cl-check-type observe mixed)

  (seq-find (lambda (buf)
              (when (and (equal (buffer-local-value 'herdr-core--attached-address buf) address)
                         (eq (buffer-local-value 'herdr-core--observing buf) (and observe t))
                         (not (herdr-core--read-buffer-p buf)))
                (or (herdr-core--buffer-live-p buf)
                    (progn (let ((kill-buffer-query-functions nil)) (1value (kill-buffer buf)))
                           nil))))
            (buffer-list)))

;; (herdr-core--attach-args :: (function (mixed mixed) mixed))
(defun herdr-core--attach-args (address observe)
  "hc arguments attaching to ADDRESS (watching only with OBSERVE)."  (cl-check-type address mixed)
  (cl-check-type observe mixed)

  (append '("attach") (and observe '("--observe"))
          (and (> herdr-core-attach-history 0)
               (list "--history" (number-to-string herdr-core-attach-history)))
          (list address)))

(declare-function eat-exec "eat" (buffer name command startfile switches))
(declare-function eat-term-delete "eat" (terminal))
(declare-function eat-term-beginning "eat" (terminal))
(declare-function eat-term-end "eat" (terminal))
(defvar eat-terminal)

;; (herdr-core-reattach-buffer :: (function (mixed) mixed))
(defun herdr-core-reattach-buffer (buffer)
  "Run `hc attach' again in BUFFER, an attach buffer whose process ended.
The address and the observe flag are the buffer's own.  Its old screen
stays above the new session.  Return BUFFER, or nil when BUFFER is not
an attach buffer or eat is not loaded."  (cl-check-type buffer mixed)

  (when (and (buffer-live-p buffer) (fboundp 'eat-exec)
             (buffer-local-value 'herdr-core--attached-address buffer))
    (with-current-buffer buffer
      (let ((command (apply #'herdr-core--command
                            (herdr-core--attach-args herdr-core--attached-address
                                                     herdr-core--observing))))
        (when (and (boundp 'eat-terminal) eat-terminal)
          (let ((inhibit-read-only t))
            (remove-text-properties (eat-term-beginning eat-terminal) (eat-term-end eat-terminal)
                                    '(read-only nil field nil)))
          (eat-term-delete eat-terminal)
          (setq eat-terminal nil))
        (eat-exec buffer (buffer-name) (car command) nil (cdr command))
        buffer))))

;; (herdr-core--create-attach-buffer :: (function (mixed (or mixed nil) (or mixed nil)) mixed))
(defun herdr-core--create-attach-buffer (address &optional observe action)
  "Attach to ADDRESS in a new buffer (watching only with OBSERVE) and show it.
ACTION is the `display-buffer' action, same window by default."  (cl-check-type address mixed)
  (cl-check-type observe mixed)
  (cl-check-type action mixed)

  (let* ((name (herdr-core-buffer-name address (and observe "observe")))
         (command (apply #'herdr-core--command (herdr-core--attach-args address observe)))
         (buf (funcall herdr-core-terminal-function name (car command) (cdr command) action)))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (setq herdr-core--attached-address address
              herdr-core--observing (and observe t))
        (when herdr-core-attach-header-line
          (setq header-line-format herdr-core--header-line-format))
        (run-hooks 'herdr-core-attach-hook)))
    buf))

;; (herdr-core--attach-agent :: (function (mixed (or mixed nil) (or mixed nil) (or mixed nil)) mixed))
(defun herdr-core--attach-agent (agent &optional reattach action observe)
  "Pop to the buffer attached to AGENT, creating it if needed.
With REATTACH, drop an existing buffer and attach afresh.  ACTION is the
`display-buffer' action, else the `attach' (or `observe') one.  With
OBSERVE, watch only."  (cl-check-type agent mixed)
  (cl-check-type reattach mixed)
  (cl-check-type action mixed)
  (cl-check-type observe mixed)

  (let* ((address (alist-get 'address agent))
         (action (or action (herdr-core--display-action (if observe 'observe 'attach))))
         (buf (herdr-core--find-attach-buffer address observe)))
    (if (and buf (not reattach))
        (progn (pop-to-buffer buf (or action '((display-buffer-same-window)))) buf)
      (when buf
        (let ((kill-buffer-query-functions nil))
          (1value (kill-buffer buf))))
      (herdr-core--create-attach-buffer address observe action))))

;; (herdr-core--buffer-kind :: (function (mixed) mixed))
(defun herdr-core--buffer-kind (buf)
  "BUF's naming kind: nil, \"observe\" or \"read\"."  (cl-check-type buf mixed)

  (cond ((buffer-local-value 'herdr-core--observing buf) "observe")
        ((herdr-core--read-buffer-p buf) "read")))

;; (herdr-core--sync-attach-buffer-names :: (function () mixed))
(defun herdr-core--sync-attach-buffer-names ()
  "Rename attach and read buffers whose agent's session title changed."
  (dolist (buf (buffer-list))
    (when-let* ((address (buffer-local-value 'herdr-core--attached-address buf)))
      (let* ((kind (herdr-core--buffer-kind buf))
             (prefix (herdr-core--base-buffer-name address kind)))
        (unless (string-prefix-p prefix (buffer-name buf))
          (with-current-buffer buf
            (rename-buffer (herdr-core-buffer-name address kind) t)))))))

;; (herdr-core--attach-buffers :: (function () mixed))
(defun herdr-core--attach-buffers ()
  "Live attach buffers, most recently selected first."
  (seq-filter (lambda (buf)
                (and (buffer-local-value 'herdr-core--attached-address buf)
                     (not (herdr-core--read-buffer-p buf))
                     (herdr-core--buffer-live-p buf)))
              (buffer-list)))

;; (herdr-core-attach-in-window :: (function (mixed mixed (or mixed nil)) mixed))
(defun herdr-core-attach-in-window (window agent &optional observe)
  "Attach to AGENT in WINDOW (watching only with OBSERVE); its buffer."  (cl-check-type window mixed)
  (cl-check-type agent mixed)
  (cl-check-type observe mixed)

  (with-selected-window window
    (herdr-core--attach-agent agent nil '((display-buffer-same-window)) observe)))

;;; Layouts

;; (herdr-core--balance-layout-root :: (function (mixed) mixed))
(defun herdr-core--balance-layout-root (root)
  "Balance ROOT's window tree after a layout change."  (cl-check-type root mixed)

  (1value (balance-windows (or (window-parent root) root))))

;; (herdr-core--split :: (function (mixed mixed mixed) mixed))
(defun herdr-core--split (window n direction)
  "Split WINDOW into N windows along DIRECTION (`right' or `below'); the list."  (cl-check-type window mixed)
  (cl-check-type n mixed)
  (cl-check-type direction mixed)

  (let ((windows (list window)))
    ;; (var windows :: (list mixed))
    (dotimes (_ (1- n))
      (push (split-window (car windows) nil direction) windows))
    (nreverse windows)))

;; (herdr-core-layout-windows :: (function (mixed (or mixed nil)) mixed))
(defun herdr-core-layout-windows (n &optional layout)
  "Make N windows in LAYOUT (default `herdr-core-layout'); return them in order."  (cl-check-type n mixed)
  (cl-check-type layout mixed)

  (let* ((layout (or layout herdr-core-layout))
         (root (progn (when herdr-core-layout-delete-other-windows (1value (delete-other-windows)))
                      (selected-window)))
         (windows
          (pcase layout
            ('rows (herdr-core--split root n 'below))
            ('grid
             (let* ((cols (ceiling (sqrt n)))
                    (rows (ceiling n cols))
                    (columns (herdr-core--split root cols 'right))
                    (all nil) (left n))
               (dolist (col columns)
                 (let ((k (max 1 (min left rows))))
                   (setq all (append all (herdr-core--split col k 'below))
                         left (- left k))))
               (seq-take all n)))
            (_ (herdr-core--split root n 'right)))))
    (herdr-core--balance-layout-root root)
    windows))

;; (herdr-core-show-several :: (function (mixed (or mixed nil)) mixed))
(defun herdr-core-show-several (agents &optional observe)
  "Show AGENTS side by side in `herdr-core-layout' (at most `herdr-core-layout-max').
With OBSERVE, watch only.  Returns their buffers."  (cl-check-type agents mixed)
  (cl-check-type observe mixed)

  (let ((agents (seq-take agents (max 1 herdr-core-layout-max))))
    (unless agents (user-error "No agents to show"))
    (if (functionp herdr-core-layout)
        (funcall herdr-core-layout agents)
      (let* ((windows (herdr-core-layout-windows (length agents)))
             (buffers (seq-mapn (lambda (w a) (herdr-core-attach-in-window w a observe))
                                windows agents)))
        (select-window (car windows))
        buffers))))

;;;###autoload
;; (herdr-core-attach-several :: (function ((or mixed nil)) mixed))
(defun herdr-core-attach-several (&optional observe)
  "Pick agents one by one (empty input ends) and show them side by side.
With prefix OBSERVE, watch only."
  (interactive "P")  (cl-check-type observe mixed)

  (let ((pool (herdr-core--fetch-agents-sync)) picked)
    (1value
     (catch 'done
       (while (and pool (< (length picked) herdr-core-layout-max))
         (let* ((candidates (mapcar (lambda (a) (cons (herdr-core--format-candidate a) a)) pool))
                (choice (herdr-core--completing-read
                         (format "Agent %d (empty: done): " (1+ (length picked))) candidates))
                (agent (cdr (assoc choice candidates))))
           (unless agent (throw 'done nil))
           (push agent picked)
           (setq pool (delq agent pool))))))
    (herdr-core-show-several (nreverse picked) observe)))

;;;###autoload
;; (herdr-core-attach-group :: (function ((or mixed nil)) mixed))
(defun herdr-core-attach-group (&optional by)
  "Pick a group (under `herdr-core-group-by', else by space) and show its agents
side by side.  With a prefix argument, choose BY first."
  (interactive
   (list (and current-prefix-arg
              (intern (completing-read "Group by: " '("machine" "space" "tab" "kind" "status")
                                       nil t)))))  (cl-check-type by mixed)

  (let ((group (herdr-core--pick-group (or by herdr-core-group-by 'space) "Group: ")))
    (herdr-core-show-several (cdr group))))

;;; Switching

;; (herdr-core--current-address :: (function () mixed))
(defun herdr-core--current-address ()
  "The agent address of the current buffer (attach, read or list row), or nil."
  (or herdr-core--attached-address
      (and (derived-mode-p 'herdr-core-agents-mode) (herdr-core--list-address))))

;;;###autoload
;; (herdr-core-last-agent :: (function () mixed))
(defun herdr-core-last-agent ()
  "Pop to the most recently used agent buffer other than the current one."
  (interactive)
  (pop-to-buffer (or (seq-find (lambda (b) (not (eq b (current-buffer))))
                               (herdr-core--attach-buffers))
                     (user-error "No other agent buffer"))
                 (herdr-core--display-action 'switch)))

;; (herdr-core--agent-at-address :: (function (mixed) mixed))
(defun herdr-core--agent-at-address (address)
  "The known agent at ADDRESS, or an address-only agent record."  (cl-check-type address mixed)

  (or (herdr-core--find-agent address) `((address . ,address))))

;;;###autoload
;; (herdr-core-show-agent :: (function (mixed) mixed))
(defun herdr-core-show-agent (address)
  "Raise Emacs and show the agent at ADDRESS in another window.
Run from outside Emacs (a notification click) via emacsclient."
  (interactive (list (alist-get 'address (herdr-core--pick-agent "Show agent: "))))  (cl-check-type address mixed)

  (select-frame-set-input-focus (selected-frame))
  (herdr-core--attach-agent (herdr-core--agent-at-address address)
                            nil (herdr-core--display-action 'show)))

;;;###autoload
;; (herdr-core-switch-agent :: (function () mixed))
(defun herdr-core-switch-agent ()
  "Pick an agent and show its buffer (attaching when there is none)."
  (interactive)
  (herdr-core--attach-agent (herdr-core--pick-agent "Switch to agent: ")))

;; (herdr-core--cycle-pool :: (function (mixed mixed) mixed))
(defun herdr-core--cycle-pool (agents current)
  "AGENTS within `herdr-core-cycle-scope' of the CURRENT agent."  (cl-check-type agents mixed)
  (cl-check-type current mixed)

  (if (or (eq herdr-core-cycle-scope 'all) (null current))
      agents
    (let ((key herdr-core-cycle-scope))
      (seq-filter (lambda (a) (equal (alist-get key a) (alist-get key current))) agents))))

;; (herdr-core--next :: (function (mixed mixed mixed (or mixed nil)) mixed))
(defun herdr-core--next (agents address step &optional pred)
  "The agent STEP (1 or -1) from ADDRESS in AGENTS satisfying PRED, wrapping."  (cl-check-type agents mixed)
  (cl-check-type address mixed)
  (cl-check-type step mixed)
  (cl-check-type pred mixed)

    (let* ((pool (if pred (seq-filter pred agents) agents))
         (n (length agents))
         (i (seq-position agents address (lambda (a addr) (equal (alist-get 'address a) addr)))))
    (cond
     ((null pool) nil)
     ((null i) (if (> step 0) (car pool) (car (last pool))))
     (t (let ((k 1) found)
          ;; (var k :: number)
          (while (and (not found) (<= k n))
            (let ((a (nth (mod (+ i (* k step)) n) agents)))
              (when (or (null pred) (funcall pred a)) (setq found a)))
            (setq k (herdr-core--increment-integer k)))
          found)))))

;; (herdr-core--cycle :: (function (mixed (or mixed nil) (or mixed nil)) mixed))
(defun herdr-core--cycle (step &optional pred what)
  "Show the agent STEP away from the current one satisfying PRED; WHAT names it."  (cl-check-type step mixed)
  (cl-check-type pred mixed)
  (cl-check-type what mixed)

  (let* ((agents (herdr-core--fetch-agents-sync))
         (address (herdr-core--current-address))
         (pool (herdr-core--cycle-pool agents (herdr-core--find-agent address)))
         (next (herdr-core--next pool address step pred)))
    (unless next (user-error "No %s" (or what "other agent")))
    (herdr-core--attach-agent next nil (herdr-core--display-action 'switch))))

;;;###autoload
;; (herdr-core-next-agent :: (function () mixed))
(defun herdr-core-next-agent ()
  "Show the next agent in list order (within `herdr-core-cycle-scope')."
  (interactive)
  (herdr-core--cycle 1))

;;;###autoload
;; (herdr-core-previous-agent :: (function () mixed))
(defun herdr-core-previous-agent ()
  "Show the previous agent in list order (within `herdr-core-cycle-scope')."
  (interactive)
  (herdr-core--cycle -1))

;;;###autoload
;; (herdr-core-goto-blocked :: (function () mixed))
(defun herdr-core-goto-blocked ()
  "Show the next blocked agent: the first one, or the one after the current."
  (interactive)
  (let ((herdr-core-cycle-scope 'all))
    (herdr-core--cycle 1 (lambda (a) (equal (alist-get 'status a) "blocked")) "blocked agents")))

;;;###autoload
;; (herdr-core-next-attention :: (function () mixed))
(defun herdr-core-next-attention ()
  "Show the next agent in `herdr-core-attention-statuses'."
  (interactive)
  (let ((herdr-core-cycle-scope 'all))
    (herdr-core--cycle 1 (lambda (a) (member (alist-get 'status a) herdr-core-attention-statuses))
                       "agents needing attention")))

;; (herdr-core--pick-in :: (function (mixed mixed) mixed))
(defun herdr-core--pick-in (agents prompt)
  "Show the only one of AGENTS, else pick one with PROMPT."  (cl-check-type agents mixed)
  (cl-check-type prompt mixed)

  (herdr-core--attach-agent (if (cdr agents) (herdr-core--pick-from agents prompt) (car agents))
                            nil (herdr-core--display-action 'switch)))

;; (herdr-core--pick-group :: (function (mixed mixed) mixed))
(defun herdr-core--pick-group (by prompt)
  "Pick a group of agents under BY with PROMPT; (GROUP . AGENTS)."  (cl-check-type by mixed)
  (cl-check-type prompt mixed)

  (let* ((groups (seq-filter #'car (herdr-core-groups (herdr-core--fetch-agents-sync) by)))
         (candidates (mapcar (lambda (g)
                               (cons (format "%s · %s" (car g) (herdr-core--count-phrase (cdr g))) g))
                             groups)))
    (unless candidates (user-error "No agents"))
    (cdr (assoc (herdr-core--completing-read prompt candidates nil t) candidates))))

;; (herdr-core--machines-by-attention :: (function (mixed) mixed))
(defun herdr-core--machines-by-attention (machines)
  "MACHINES ordered by their first agent's place in the list."  (cl-check-type machines mixed)

  (let ((order (mapcar (lambda (a) (alist-get 'machine a)) (herdr-core-list))))
    (sort machines (lambda (a b) (< (or (seq-position order (alist-get 'name a)) 999)
                                    (or (seq-position order (alist-get 'name b)) 999))))))

;;;###autoload
;; (herdr-core-switch-machine :: (function (mixed) mixed))
(defun herdr-core-switch-machine (machine)
  "Pick a MACHINE (this host, ssh and pod machines), then one of its agents."
  (interactive
   (let* ((_ (herdr-core--fetch-agents-sync))
          (machines (seq-filter (lambda (m) (alist-get 'agents m)) (herdr-core-machines)))
          (candidates (mapcar (lambda (m)
                                (cons (format "%s (%s, %s) · %s" (alist-get 'name m) (alist-get 'kind m)
                                              (alist-get 'state m)
                                              (herdr-core--count-phrase (alist-get 'agents m)))
                                      m))
                              (herdr-core--machines-by-attention machines))))
     (unless candidates (user-error "No machine has agents"))
     (list (alist-get 'name (cdr (assoc (herdr-core--completing-read "Machine: " candidates nil t)
                                        candidates))))))  (cl-check-type machine mixed)

  (herdr-core--pick-in (seq-filter (lambda (a) (equal (alist-get 'machine a) machine))
                                   (herdr-core--fetch-agents-sync))
                       (format "Agent on %s: " machine)))

;;;###autoload
;; (herdr-core-switch-space :: (function () mixed))
(defun herdr-core-switch-space ()
  "Pick a space (`herdr-core-space-label'), then one of its agents."
  (interactive)
  (let ((group (herdr-core--pick-group 'space "Space: ")))
    (herdr-core--pick-in (cdr group) (format "Agent in %s: " (car group)))))

;; (herdr-core--space-tab :: (function (mixed) mixed))
(defun herdr-core--space-tab (agent)
  "AGENT's \"space / tab\"."  (cl-check-type agent mixed)

  (format "%s / %s" (or (alist-get 'space agent) "-")
          (or (alist-get 'tab agent) (herdr-core--agent-display-name agent))))

;;;###autoload
;; (herdr-core-switch-tab :: (function () mixed))
(defun herdr-core-switch-tab ()
  "Pick a tab (space / tab), then its agent."
  (interactive)
  (let ((group (herdr-core--pick-group #'herdr-core--space-tab "Tab: ")))
    (herdr-core--pick-in (cdr group) (format "Agent in %s: " (car group)))))

;;;###autoload
;; (herdr-core-attach-terminal :: (function (mixed (or mixed nil)) mixed))
(defun herdr-core-attach-terminal (address &optional observe)
  "Attach to any terminal at ADDRESS: finished, unlabelled or hidden ones too,
or an address typed in.  With prefix OBSERVE, watch only."
  (interactive
   (progn
     (herdr-core--fetch-agents-sync)
       (let (candidates)
         ;; (var candidates :: mixed)
       (maphash (lambda (addr r)
                  (push (cons (format "%s · %s · %s" addr (alist-get 'state r)
                                      (herdr-core--agent-display-name (herdr-core--agent r)))
                              addr)
                        candidates))
                herdr-core--terminals)
       (let* ((sorted-candidates
               (sort candidates (lambda (a b) (string< (cdr a) (cdr b)))))
              (choice (herdr-core--completing-read "Attach to terminal: " sorted-candidates)))
         (list (or (cdr (assoc choice sorted-candidates)) choice) current-prefix-arg)))))  (cl-check-type address mixed)
  (cl-check-type observe mixed)

  (when (string-empty-p address) (user-error "No terminal"))
  (herdr-core--attach-agent (or (herdr-core--find-agent address) `((address . ,address)))
                            nil nil observe))

;;;###autoload
;; (herdr-core-attach-agent :: (function ((or mixed nil)) mixed))
(defun herdr-core-attach-agent (&optional reattach)
  "Pick an agent and attach to it in its own buffer (ctrl+\\ detaches).
With prefix REATTACH, replace an existing buffer with a fresh attach."
  (interactive "P")  (cl-check-type reattach mixed)

  (herdr-core--attach-agent (herdr-core--pick-agent "Attach to agent: ") reattach))

;;;###autoload
;; (herdr-core-observe-agent :: (function () mixed))
(defun herdr-core-observe-agent ()
  "Pick an agent and watch it without typing (hc attach --observe)."
  (interactive)
  (herdr-core--attach-agent (herdr-core--pick-agent "Watch agent: ") nil nil t))

;;; Read buffers and renderers

(defvar-keymap herdr-core-read-mode-map
  :parent special-mode-map
  "g" #'herdr-core-read-refresh
  "f" #'herdr-core-read-toggle-follow
  "a" #'herdr-core-read-attach
  "s" #'herdr-core-read-send
  "d" #'herdr-core-read-open-diff
  "TAB" #'forward-button
  "<backtab>" #'backward-button)

(define-derived-mode herdr-core-read-mode special-mode "Herdr-Read"
  "An agent's screen and history (hc read), with what it produced rendered:
links, files, images and diffs (`herdr-core-renderers').
\\{herdr-core-read-mode-map}"
  (1value (setq-local revert-buffer-function (lambda (&rest _) (herdr-core-read-refresh))))
  (setq truncate-lines nil))

;; (herdr-core--read-stamp-of :: (function (mixed) mixed))
(defun herdr-core--read-stamp-of (address)
  "What a read of ADDRESS is current for."  (cl-check-type address mixed)

  (when-let* ((r (gethash address herdr-core--terminals)))
    (list (alist-get 'state (herdr-core--status-record r)) (alist-get 'turn r) (alist-get 'status_ms r))))

;; (herdr-core-render :: (function (mixed mixed mixed) mixed))
(defun herdr-core-render (beg end agent)
  "Run `herdr-core-renderers' over BEG..END for AGENT."  (cl-check-type beg mixed)
  (cl-check-type end mixed)
  (cl-check-type agent mixed)

  (let ((inhibit-read-only t)
        (end (copy-marker end)))
    (dolist (fn herdr-core-renderers)
      (save-excursion
        (condition-case err
            (funcall fn beg (marker-position end) agent)
          (error (message "herdr-core: renderer %s failed: %s" fn (error-message-string err))))))))

;; (herdr-core--fill-read-buffer :: (function (mixed mixed mixed) mixed))
(defun herdr-core--fill-read-buffer (buffer address text)
  "Fill read BUFFER for ADDRESS with TEXT and render it."  (cl-check-type buffer mixed)
  (cl-check-type address mixed)
  (cl-check-type text mixed)

  (with-current-buffer buffer
    (unless (derived-mode-p 'herdr-core-read-mode)
      (1value (herdr-core-read-mode))
      (setq herdr-core--read-follow herdr-core-read-follow))
    (setq herdr-core--attached-address address
          herdr-core--read-stamp (herdr-core--read-stamp-of address))
    (let ((inhibit-read-only t)
          (agent (or (herdr-core--find-agent address) `((address . ,address)
                                                       (machine . ,(herdr-core--machine address))))))
      (1value (remove-overlays))
      (1value (erase-buffer))
      (insert text)
      (herdr-core-render (1value (point-min)) (point-max) agent))
    (goto-char (point-max))
    (run-hooks 'herdr-core-read-hook)
    buffer))

;; (herdr-core--find-read-buffer :: (function (mixed) mixed))
(defun herdr-core--find-read-buffer (address)
  "The read buffer of ADDRESS, or nil."  (cl-check-type address mixed)

  (seq-find (lambda (b) (and (herdr-core--read-buffer-p b)
                             (equal (buffer-local-value 'herdr-core--attached-address b) address)))
            (buffer-list)))

;; (herdr-core--read :: (function (mixed (or mixed nil)) mixed))
(defun herdr-core--read (address &optional no-display)
  "Show the screen and history of the agent at ADDRESS in its read buffer.
With NO-DISPLAY, only refill it."  (cl-check-type address mixed)
  (cl-check-type no-display mixed)

  (herdr-core--hc (list "read" "--lines" (number-to-string herdr-core-read-lines) address)
                  (lambda (_code out)
                    (let ((buf (or (herdr-core--find-read-buffer address)
                                   (get-buffer-create (herdr-core-buffer-name address "read")))))
                      (herdr-core--fill-read-buffer buf address out)
                      (unless no-display
                        (pop-to-buffer buf (herdr-core--display-action 'read)))))))

;; (herdr-core--follow-reads :: (function () mixed))
(defun herdr-core--follow-reads ()
  "Read again every following read buffer whose agent's turn or status moved."
  (dolist (buf (buffer-list))
    (when (and (herdr-core--read-buffer-p buf) (buffer-local-value 'herdr-core--read-follow buf))
      (let ((address (buffer-local-value 'herdr-core--attached-address buf)))
        (unless (equal (buffer-local-value 'herdr-core--read-stamp buf)
                       (herdr-core--read-stamp-of address))
          (with-current-buffer buf
            (setq herdr-core--read-stamp (herdr-core--read-stamp-of address)))
          (herdr-core--read address t))))))

;;;###autoload
;; (herdr-core-read-agent :: (function () mixed))
(defun herdr-core-read-agent ()
  "Pick an agent and show its screen and history (hc read), rendered."
  (interactive)
  (herdr-core--read (alist-get 'address (herdr-core--pick-agent "Read agent: "))))

;; (herdr-core-read-refresh :: (function () mixed))
(defun herdr-core-read-refresh ()
  "Read this buffer's agent again."
  (interactive)
  (herdr-core--read herdr-core--attached-address t))

;; (herdr-core-read-toggle-follow :: (function () mixed))
(defun herdr-core-read-toggle-follow ()
  "Toggle reading again when the agent's turn or status changes."
  (interactive)
  (setq herdr-core--read-follow (not herdr-core--read-follow))
  (message "herdr-core: follow %s" (if herdr-core--read-follow "on" "off")))

;; (herdr-core--this-agent :: (function () mixed))
(defun herdr-core--this-agent ()
  "The agent this buffer shows."
  (or (herdr-core--find-agent herdr-core--attached-address)
      `((address . ,herdr-core--attached-address))))

;; (herdr-core-read-attach :: (function () mixed))
(defun herdr-core-read-attach ()
  "Attach to this read buffer's agent."
  (interactive)
  (herdr-core--attach-agent (herdr-core--this-agent)))

;; (herdr-core-read-send :: (function (mixed) mixed))
(defun herdr-core-read-send (text)
  "Send TEXT to this read buffer's agent."
  (interactive "sSend: ")  (cl-check-type text mixed)

  (herdr-core--send (herdr-core--this-agent) text))

;; (herdr-core-render-ansi :: (function (mixed mixed mixed) mixed))
(defun herdr-core-render-ansi (beg end _agent)
  "Turn ANSI escapes in BEG..END into faces."  (cl-check-type beg mixed)
  (cl-check-type end mixed)

  (1value (ansi-color-apply-on-region beg end)))

;; (herdr-core--button-at-p :: (function (mixed) mixed))
(defun herdr-core--button-at-p (pos)
  "Non-nil when POS is already in a button."  (cl-check-type pos mixed)

  (button-at pos))

;; (herdr-core-render-links :: (function (mixed mixed mixed) mixed))
(defun herdr-core-render-links (beg end _agent)
  "Make URLs in BEG..END buttons (`herdr-core-browse-url-function')."  (cl-check-type beg mixed)
  (cl-check-type end mixed)

  (goto-char beg)
  (while (re-search-forward herdr-core-url-regexp end t)
    (let ((url (match-string-no-properties 0)))
      (unless (herdr-core--button-at-p (match-beginning 0))
        (make-text-button (match-beginning 0) (match-end 0)
                          'herdr-core-url url
                          'face 'herdr-core-link
                          'help-echo (concat "Open " url)
                          'action (lambda (_) (funcall herdr-core-browse-url-function url)))))))

;; (herdr-core--local-p :: (function (mixed) mixed))
(defun herdr-core--local-p (agent)
  "Non-nil when AGENT runs on this host."  (cl-check-type agent mixed)

  (equal (or (alist-get 'machine agent) "local") "local"))

;; (herdr-core--agent-file-relative :: (function (mixed mixed) mixed))
(defun herdr-core--agent-file-relative (agent path)
  "Expand relative PATH from AGENT's cwd, or `default-directory'."  (cl-check-type agent mixed)
  (cl-check-type path mixed)

  (expand-file-name path (or (alist-get 'cwd agent) default-directory)))

;; (herdr-core--agent-file :: (function (mixed mixed) mixed))
(defun herdr-core--agent-file (agent path)
  "PATH as AGENT sees it: expanded against its cwd (on this host)."  (cl-check-type agent mixed)
  (cl-check-type path mixed)

  (if (or (string-prefix-p "/" path) (string-prefix-p "~" path))
      (expand-file-name path)
    (herdr-core--agent-file-relative agent path)))

;; (herdr-core-open-file :: (function (mixed mixed (or mixed nil)) mixed))
(defun herdr-core-open-file (agent path &optional line)
  "Open PATH (at LINE) as AGENT sees it: here, or through `hc file read --on'."  (cl-check-type agent mixed)
  (cl-check-type path mixed)
  (cl-check-type line mixed)

  (if (herdr-core--local-p agent)
      (progn (funcall herdr-core-find-file-function (herdr-core--agent-file agent path))
             (when line (goto-char (point-min)) (forward-line (1- line))))
    (let* ((machine (alist-get 'machine agent))
           (got (apply #'herdr-core--call-sync
                       `("file" "read" "--on" ,machine
                         ,@(and (alist-get 'cwd agent) (list "--cwd" (alist-get 'cwd agent)))
                         ,path)))
           (buf (get-buffer-create (format "*hc file: %s:%s*" machine path))))
      (unless (eql (car got) 0)
        (user-error "herdr-core: hc file read %s on %s failed: %s" path machine (string-trim (cdr got))))
      (with-current-buffer buf
        (let ((inhibit-read-only t))
          (1value (erase-buffer))
          (insert (cdr got))
          (let ((buffer-file-name path))
            (delay-mode-hooks (set-auto-mode)))
          (setq buffer-read-only t))
        (1value (goto-char (1value (point-min))))
        (when line (forward-line (1- line))))
      (pop-to-buffer buf '(nil (inhibit-same-window . t)))
      buf)))

;; (herdr-core-render-files :: (function (mixed mixed mixed) mixed))
(defun herdr-core-render-files (beg end agent)
  "Make file paths in BEG..END buttons: existing ones here, absolute ones elsewhere."  (cl-check-type beg mixed)
  (cl-check-type end mixed)
  (cl-check-type agent mixed)

  (goto-char beg)
  (let ((local (herdr-core--local-p agent)))
    (while (re-search-forward herdr-core-file-regexp end t)
      (let* ((path (match-string-no-properties 1))
             (line (and (match-string 2) (string-to-number (match-string 2))))
             (b (match-beginning 1)) (e (or (match-end 2) (match-end 1))))
        (when (and (not (herdr-core--button-at-p b))
                   (not (string-match-p "\\`/+\\'" path))
                   (if local (file-exists-p (herdr-core--agent-file agent path))
                     (string-prefix-p "/" path)))
          (make-text-button b e
                            'herdr-core-file path
                            'face 'herdr-core-link
                            'help-echo (format "Open %s%s" path
                                               (if local "" (format " on %s" (alist-get 'machine agent))))
                            'action (lambda (_) (herdr-core-open-file agent path line))))))))

;; (herdr-core--create-image :: (function (mixed (or mixed nil)) mixed))
(defun herdr-core--create-image (file-or-data &optional data-p)
  "An image of FILE-OR-DATA (bytes when DATA-P), or nil when this Emacs cannot show it."  (cl-check-type file-or-data mixed)
  (cl-check-type data-p mixed)

  (ignore-errors
    (let ((image (create-image file-or-data nil data-p :max-width herdr-core-image-max-width)))
      (and image (display-images-p) (image-type-available-p (plist-get (cdr image) :type))
           image))))

;; (herdr-core--remote-image-data :: (function (mixed mixed) mixed))
(defun herdr-core--remote-image-data (agent path)
  "PATH's bytes on AGENT's machine (`hc exec --on M base64 PATH'), or nil."  (cl-check-type agent mixed)
  (cl-check-type path mixed)

  (let ((got (herdr-core--call-sync "exec" "--on" (alist-get 'machine agent) "base64" path)))
    (and (eql (car got) 0)
         (ignore-errors (base64-decode-string (replace-regexp-in-string "[[:space:]]" "" (cdr got)))))))

;; (herdr-core--insert-image-after :: (function (mixed mixed mixed) mixed))
(defun herdr-core--insert-image-after (pos image path)
  "Show IMAGE of PATH on its own line after the line at POS; return its overlay."  (cl-check-type pos mixed)
  (cl-check-type image mixed)
  (cl-check-type path mixed)

  (save-excursion
    (goto-char pos)
    (let ((ov (make-overlay (line-end-position) (line-end-position))))
      (overlay-put ov 'herdr-core-image path)
      ;; Strings compare without their properties: this one is "\n " for any image.
      (1value (overlay-put ov 'after-string
                           (1value (concat "\n" (1value (propertize " " 'display image))))))
      ov)))

;; (herdr-core--remote-image-action :: (function (mixed mixed) mixed))
(defun herdr-core--remote-image-action (agent path)
  "Button action fetching PATH from AGENT's machine and showing it."  (cl-check-type agent mixed)
  (cl-check-type path mixed)

  (lambda (button)
    (let ((image (herdr-core--create-image
                  (or (herdr-core--remote-image-data agent path)
                      (user-error "Cannot fetch %s" path))
                  t)))
      (unless image (user-error "Cannot show %s here" path))
      (herdr-core--insert-image-after (button-start button) image path))))

;; (herdr-core-render-images :: (function (mixed mixed mixed) mixed))
(defun herdr-core-render-images (beg end agent)
  "Show image files named in BEG..END inline, below their line.
Remote ones per `herdr-core-render-remote-images'."  (cl-check-type beg mixed)
  (cl-check-type end mixed)
  (cl-check-type agent mixed)

  (goto-char beg)
  (let ((local (herdr-core--local-p agent)))
    (while (re-search-forward herdr-core-file-regexp end t)
      (let* ((path (match-string-no-properties 1))
             (b (match-beginning 1)) (e (match-end 1)))
        (when (and (string-match-p herdr-core-image-regexp path)
                   (not (herdr-core--button-at-p b)))
          (cond
           (local
            (let ((file (herdr-core--agent-file agent path)))
              (when-let* ((image (and (file-exists-p file) (herdr-core--create-image file))))
                (herdr-core--insert-image-after b image path))))
           ((not (and herdr-core-render-remote-images (string-prefix-p "/" path))))
           ((eq herdr-core-render-remote-images 'inline)
            (when-let* ((data (herdr-core--remote-image-data agent path))
                        (image (herdr-core--create-image data t)))
              (herdr-core--insert-image-after b image path)))
           (t
            (make-text-button b e
                              'herdr-core-image path
                              'face 'herdr-core-link
                              'help-echo (format "Show %s from %s" path (alist-get 'machine agent))
                              'action (herdr-core--remote-image-action agent path)))))))))

;; (herdr-core--diff-line-regexp :: mixed)
(defconst herdr-core--diff-line-regexp
  "\\(?:[-+ @\\]\\|diff \\|index \\|new file\\|deleted file\\|similarity\\|rename \\|old mode\\|new mode\\)"
  "Lines that continue a diff.")

;; (herdr-core--diff-regions :: (function (mixed mixed) mixed))
(defun herdr-core--diff-regions (beg end)
  "Diffs in BEG..END: a list of (START . END)."  (cl-check-type beg mixed)
  (cl-check-type end mixed)

  (goto-char beg)
  (let (regions)
    (while (re-search-forward "^\\(?:diff --git \\|--- \\S-.*\n\\+\\+\\+ \\)" end t)
      (let ((start (match-beginning 0)))
        ;; From inside a non-empty line, `forward-line' always reports 0.
        (1value (forward-line 1))
        (while (and (< (point) end) (not (eolp)) (looking-at herdr-core--diff-line-regexp))
          (1value (forward-line 1)))
        (push (cons start (point)) regions)))
    (nreverse regions)))

;; (herdr-core-render-diffs :: (function (mixed mixed mixed) mixed))
(defun herdr-core-render-diffs (beg end _agent)
  "Color diffs in BEG..END as `diff-mode' does; `d' opens one in a diff buffer."  (cl-check-type beg mixed)
  (cl-check-type end mixed)

  (1value (require 'diff-mode))
  (dolist (region (herdr-core--diff-regions beg end))
    (let ((ov (make-overlay (car region) (cdr region))))
      (overlay-put ov 'herdr-core-diff t)
      (overlay-put ov 'help-echo "d: open this diff in diff-mode"))
    (goto-char (car region))
    (while (< (point) (cdr region))
      (let ((face (cond ((looking-at "\\(?:diff \\|index \\|--- \\|\\+\\+\\+ \\)") 'diff-file-header)
                        ((looking-at "@@") 'diff-hunk-header)
                        ((looking-at "\\+") 'diff-added)
                        ((looking-at "-") 'diff-removed))))
        (when face
          (overlay-put (make-overlay (line-beginning-position) (min (1+ (line-end-position)) (cdr region)))
                       'face face)))
      (1value (forward-line 1)))))

;; (herdr-core-read-open-diff :: (function () mixed))
(defun herdr-core-read-open-diff ()
  "Open the diff at point in a `diff-mode' buffer."
  (interactive)
  (let ((ov (seq-find (lambda (o) (overlay-get o 'herdr-core-diff)) (overlays-at (point)))))
    (unless ov (user-error "No diff here"))
    (let ((text (buffer-substring-no-properties (overlay-start ov) (overlay-end ov)))
          (buf (get-buffer-create (format "*hc diff: %s*" (herdr-core-title herdr-core--attached-address)))))
      (with-current-buffer buf
        (let ((inhibit-read-only t))
          (1value (erase-buffer))
          (insert text))
        (1value (diff-mode))
        (1value (goto-char (1value (point-min)))))
      (pop-to-buffer buf '(nil (inhibit-same-window . t)))
      buf)))

;;; Talking to agents

;; (herdr-core--detect-language :: (function () mixed))
(defun herdr-core--detect-language ()
  "Derive a fence language name from `major-mode'."
  (let ((name (symbol-name major-mode)))
    (cond
     ((string-match "\\`\\(.+\\)-ts-mode\\'" name) (match-string 1 name))
     ((string-match "\\`\\(.+\\)-mode\\'" name) (match-string 1 name))
     (t name))))

;; (herdr-core--region-or-line-bounds :: (function () mixed))
(defun herdr-core--region-or-line-bounds ()
  "Return (BEG END) for the active region, or the line at point."
  (if (use-region-p)
      (list (region-beginning) (region-end))
    (list (line-beginning-position) (line-end-position))))

;; (herdr-core-format-region :: (function (mixed mixed) mixed))
(defun herdr-core-format-region (beg end)
  "Format region BEG..END as a fenced code block with metadata."  (cl-check-type beg mixed)
  (cl-check-type end mixed)

  (let* ((lang (herdr-core--detect-language))
         (file (buffer-file-name))
         (proj (project-current))
         (root (and proj (project-root proj)))
         (rel-path (if (and file root)
                       (file-relative-name file root)
                     (and file (file-name-nondirectory file))))
         (line-beg (line-number-at-pos beg t))
         (line-end (line-number-at-pos end t))
         (branch (and root (vc-git--symbolic-ref root)))
         (text (buffer-substring-no-properties beg end))
         (meta (delq nil (list (and root (format "project: %s" (abbreviate-file-name root)))
                               (and branch (format "branch: %s" branch))))))
    (concat "```" lang " " (or rel-path "") (format " L%d-L%d" line-beg line-end) "\n"
            text
            (unless (string-suffix-p "\n" text) "\n")
            "```\n"
            (when meta (concat "\n" (string-join meta "\n") "\n")))))

;; (herdr-core-region-format-function :: mixed)
(defcustom herdr-core-region-format-function #'herdr-core-format-region
  "Function of (BEG END) returning the text `herdr-core-send-region' sends."
  :type '(choice (const :tag "Fenced block with file, lines, project, branch" herdr-core-format-region)
                 (const :tag "The text as is" buffer-substring-no-properties)
                 function)
  :group 'herdr-core-picker)

;; (herdr-core--report :: (function (mixed mixed) mixed))
(defun herdr-core--report (verb agent)
  "A callback reporting hc VERB on AGENT."  (cl-check-type verb mixed)
  (cl-check-type agent mixed)

  (lambda (code out)
    (if (zerop code)
        (message "herdr-core: %s %s" verb (herdr-core--agent-display-name agent))
      (message "herdr-core: hc %s %s refused: %s" verb (alist-get 'address agent) (string-trim out)))))

;; (herdr-core--send :: (function (mixed mixed (or mixed nil)) mixed))
(defun herdr-core--send (agent text &optional force)
  "Send TEXT to AGENT with `hc send' (paste, then Enter); FORCE types even
when it is blocked."  (cl-check-type agent mixed)
  (cl-check-type text mixed)
  (cl-check-type force mixed)

  (let ((address (alist-get 'address agent)))
    (herdr-core--hc (append '("send") (and force '("--force")) (list address text))
                    (lambda (code out)
                      (if (zerop code)
                          (message "herdr-core: sent to %s" (herdr-core--agent-display-name agent))
                        (message "herdr-core: hc send %s refused (blocked or gone?): %s"
                                 address (string-trim out)))))))

;; (herdr-core--target-agent :: (function (mixed) mixed))
(defun herdr-core--target-agent (prompt)
  "The current buffer's agent, else one picked with PROMPT."  (cl-check-type prompt mixed)

  (or (herdr-core--find-agent (herdr-core--current-address))
      (herdr-core--pick-agent prompt)))

;;;###autoload
;; (herdr-core-send-region :: (function (mixed mixed (or mixed nil)) mixed))
(defun herdr-core-send-region (beg end &optional force)
  "Send region BEG..END to an agent as a prompt (`hc send').
Interactively, BEG and END are the active region, or the line at point
when no region is active.  hc pastes it and presses Enter; with prefix
arg FORCE it types even into a blocked agent (answering its dialog)."
  (interactive
   (append (herdr-core--region-or-line-bounds) (list current-prefix-arg)))  (cl-check-type beg mixed)
  (cl-check-type end mixed)
  (cl-check-type force mixed)

  (when (string-match-p "\\`[[:space:]]*\\'" (buffer-substring-no-properties beg end))
    (user-error "Nothing to send"))
  (herdr-core--send (herdr-core--pick-agent "Send to agent: ")
                    (funcall herdr-core-region-format-function beg end) force))

;;;###autoload
;; (herdr-core-submit-region :: (function (mixed mixed) mixed))
(defun herdr-core-submit-region (beg end)
  "Send region BEG..END to an agent even when it is blocked (`hc send --force')."
  (interactive (herdr-core--region-or-line-bounds))  (cl-check-type beg mixed)
  (cl-check-type end mixed)

  (herdr-core-send-region beg end t))

;;;###autoload
;; (herdr-core-send-keys :: (function (mixed mixed) mixed))
(defun herdr-core-send-keys (agent keys)
  "Press KEYS (space separated: enter, esc, up, ctrl+c, y) in AGENT (`hc keys')."
  (interactive
   (let ((agent (herdr-core--target-agent "Keys to agent: ")))
     (list agent (read-string (format "Keys for %s: " (herdr-core--agent-display-name agent))))))  (cl-check-type agent mixed)
  (cl-check-type keys mixed)

  (herdr-core--hc (append (list "keys" (alist-get 'address agent)) (split-string keys))
                  (herdr-core--report "pressed keys in" agent)))

;;;###autoload
;; (herdr-core-interrupt-agent :: (function (mixed) mixed))
(defun herdr-core-interrupt-agent (agent)
  "Press AGENT's stop key (`hc interrupt')."
  (interactive (list (herdr-core--target-agent "Interrupt agent: ")))  (cl-check-type agent mixed)

  (herdr-core--hc (list "interrupt" "--json" (alist-get 'address agent))
                  (lambda (code out)
                    (let ((reply (herdr-core--parse (string-trim out))))
                      (message "herdr-core: interrupt %s: %s" (herdr-core--agent-display-name agent)
                               (if (zerop code) (or (alist-get 'outcome reply) "sent")
                                 (string-trim out)))))))

;;;###autoload
;; (herdr-core-put-file :: (function (mixed mixed) mixed))
(defun herdr-core-put-file (agent file)
  "Send FILE beside AGENT (`hc put') and put where it landed in the kill ring."
  (interactive
   (let ((agent (herdr-core--target-agent "Put a file beside agent: ")))
     (list agent (read-file-name (format "File for %s: " (herdr-core--agent-display-name agent))
                                 nil nil t))))  (cl-check-type agent mixed)
  (cl-check-type file mixed)

  (herdr-core--hc (list "put" "--json" (alist-get 'address agent) (expand-file-name file))
                  (lambda (code out)
                    (let ((path (alist-get 'path (herdr-core--parse (string-trim out)))))
                      (if (and (zerop code) path)
                          (progn (kill-new path)
                                 (message "herdr-core: put %s at %s (copied)" file path))
                        (message "herdr-core: hc put failed: %s" (string-trim out)))))))

;;;###autoload
;; (herdr-core-wait-agent :: (function (mixed) mixed))
(defun herdr-core-wait-agent (agent)
  "Notify when AGENT stops working (`hc wait'), without blocking Emacs."
  (interactive (list (herdr-core--target-agent "Wait for agent: ")))  (cl-check-type agent mixed)

  (let ((name (herdr-core--agent-display-name agent)))
    (message "herdr-core: waiting for %s" name)
    (herdr-core--hc (append '("wait" "--json")
                            (and herdr-core-wait-timeout
                                 (list "--timeout" (number-to-string herdr-core-wait-timeout)))
                            (list (alist-get 'address agent)))
                    (lambda (_code out)
                      (let* ((reply (herdr-core--parse (string-trim out)))
                             (status (alist-get 'status reply)))
                        (funcall herdr-core-notify-function
                                 (format "%s: stopped (%s)" name (or (alist-get 'reason reply) "?"))
                                 (or (and (consp status) (alist-get 'state status))
                                     (and (stringp status) status) "")
                                 (alist-get 'address agent)))))))

;;;###autoload
;; (herdr-core-rename-agent :: (function (mixed mixed) mixed))
(defun herdr-core-rename-agent (agent title)
  "Set AGENT's session TITLE (the `herdr-core-title-label' label; `hc label')."
  (interactive
   (let ((agent (herdr-core--target-agent "Rename agent: ")))
     (list agent (read-string "Title: " (herdr-core-title (alist-get 'address agent))))))  (cl-check-type agent mixed)
  (cl-check-type title mixed)

  (herdr-core--hc (list "label" "--json" (alist-get 'address agent)
                        (format "%s=%s" herdr-core-title-label title))
                  (herdr-core--report "renamed" agent)))

;;;###autoload
;; (herdr-core-kill-agent :: (function (mixed) mixed))
(defun herdr-core-kill-agent (agent)
  "End AGENT's program (`hc kill'), after asking."
  (interactive (list (herdr-core--target-agent "Kill agent: ")))  (cl-check-type agent mixed)

  (when (yes-or-no-p (format "Kill %s? " (herdr-core--agent-display-name agent)))
    (herdr-core--hc (list "kill" "--json" (alist-get 'address agent))
                    (herdr-core--report "killed" agent))))

;;;###autoload
;; (herdr-core-schema :: (function () mixed))
(defun herdr-core-schema ()
  "Show `hc schema' (the OpenRPC API) in a buffer."
  (interactive)
  (let ((got (herdr-core--call-sync "schema")))
    (with-current-buffer (get-buffer-create "*hc schema*")
      (let ((inhibit-read-only t))
        (1value (erase-buffer))
        (insert (cdr got)))
      (when (fboundp 'js-json-mode) (1value (js-json-mode)))
      (1value (goto-char (1value (point-min))))
      (pop-to-buffer (current-buffer)))))

;;; Starting agents

;; (herdr-core-project-directory :: (function () mixed))
(defun herdr-core-project-directory ()
  "The current project's root, else `default-directory'."
  (let (proj)
    (setq proj (project-current nil))
    (expand-file-name (if proj (project-root proj) default-directory))))

;; (herdr-core--sanitize-name :: (function (mixed) mixed))
(defun herdr-core--sanitize-name (str)
  "Sanitize STR to a valid hc terminal name (1-32 of a-z 0-9 - _)."  (cl-check-type str mixed)

  (let ((clean (replace-regexp-in-string "[^a-z0-9_-]" "-" (downcase str))))
    (setq clean (replace-regexp-in-string "^[^a-z]+" "" clean))
    (setq clean (replace-regexp-in-string "-+" "-" clean))
    (if (string-empty-p clean) "agent" clean)))

;; (herdr-core-default-agent-name :: (function (mixed mixed) mixed))
(defun herdr-core-default-agent-name (dir kind)
  "PROJECT-KIND for DIR and KIND."  (cl-check-type dir mixed)
  (cl-check-type kind mixed)

  (herdr-core--sanitize-name (concat (herdr-core--project-name dir) "-" kind)))

;; (herdr-core--unique-agent-name :: (function (mixed mixed) mixed))
(defun herdr-core--unique-agent-name (base agents)
  "Return BASE or BASE-N not used by any of AGENTS, at most 32 chars."  (cl-check-type base mixed)
  (cl-check-type agents mixed)

  (let ((existing (delq nil (mapcar (lambda (a) (alist-get 'name a)) agents)))
        (name (truncate-string-to-width base 32))
        (n 2))
    (while (member name existing)
      (setq name (truncate-string-to-width (format "%s-%d" base n) 32)
            n (herdr-core--increment-integer n)))
    name))

;; (herdr-core--launched-address :: (function (mixed mixed) mixed))
(defun herdr-core--launched-address (output name)
  "The address in the launcher's OUTPUT (hc's JSON line), else NAME."  (cl-check-type output mixed)
  (cl-check-type name mixed)

  (or (seq-some (lambda (line) (alist-get 'address (herdr-core--parse line)))
                (reverse (split-string output "\n" t)))
      name))

;; (herdr-core-launch-on-args :: (function (mixed) mixed))
(defun herdr-core-launch-on-args (spec)
  "(\"--on\" MACHINE) for format SPEC off this host, else nil."  (cl-check-type spec mixed)

  (let ((m (alist-get ?m spec)))
    (and m (not (equal m "local")) (list "--on" m))))

;; (herdr-core--format-spec :: (function (mixed) mixed))
(defun herdr-core--format-spec (spec)
  "SPEC (an agent spec alist) as a `format-spec' alist."  (cl-check-type spec mixed)

  `((?n . ,(or (alist-get 'name spec) "")) (?d . ,(or (alist-get 'dir spec) ""))
    (?k . ,(or (alist-get 'kind spec) "")) (?m . ,(or (alist-get 'machine spec) "local"))
    (?s . ,(or (alist-get 'space spec) "")) (?t . ,(or (alist-get 'tab spec) ""))))

;; (herdr-core-launcher-arguments :: (function (mixed) mixed))
(defun herdr-core-launcher-arguments (spec)
  "`herdr-core-launcher-args' filled in for SPEC."  (cl-check-type spec mixed)

  (let ((fspec (herdr-core--format-spec spec)))
    (mapcan (lambda (arg)
              (cond ((stringp arg) (list (format-spec arg fspec)))
                    ((functionp arg) (let ((v (funcall arg fspec)))
                                       (if (listp v) (copy-sequence v) (list v))))))
            herdr-core-launcher-args)))

;; (herdr-core--launcher-arg-machine-aware-p :: (function (mixed) mixed))
(defun herdr-core--launcher-arg-machine-aware-p (arg)
  "Return whether launcher ARG places the target machine."
  (cl-check-type arg mixed)
  (or (functionp arg) (and (stringp arg) (string-match-p "%m" arg))))

;; (herdr-core--launcher-machine-aware-p :: (function () mixed))
(defun herdr-core--launcher-machine-aware-p ()
  "Non-nil when `herdr-core-launcher-args' place the machine."
  (seq-some #'herdr-core--launcher-arg-machine-aware-p herdr-core-launcher-args))

;; (herdr-core-launch-command :: (function (mixed mixed) mixed))
(defun herdr-core-launch-command (spec callback)
  "Start SPEC's agent with `herdr-core-launcher'; CALLBACK gets its address and output."  (cl-check-type spec mixed)
  (cl-check-type callback mixed)

  (let ((name (alist-get 'name spec)))
    (herdr-core--run herdr-core-launcher (herdr-core-launcher-arguments spec)
                     (lambda (code out)
                       (if (not (zerop code))
                           (progn (message "herdr-core: FAILED to start %s: %s" name (string-trim out))
                                  (funcall callback nil out))
                         (funcall callback (herdr-core--launched-address out name) out))))))

;; (herdr-core--check-machine-launch :: (function ((or mixed nil)) mixed))
(defun herdr-core--check-machine-launch (machine)
  "Signal when MACHINE is selected but the launch command cannot target it."  (cl-check-type machine mixed)

  (when (and machine (not (equal machine "local"))
             (eq herdr-core-launch-function #'herdr-core-launch-command)
             (not (herdr-core--launcher-machine-aware-p)))
    (user-error "herdr-core-launcher-args has no %%m or `herdr-core-launch-on-args'")))

;;;###autoload
;; (herdr-core-new-agent :: (function (mixed (or mixed nil)) mixed))
(defun herdr-core-new-agent (kind &optional machine)
  "Start a KIND agent (a harness) for the current project and attach to it.
Goes through `herdr-core-launch-function' (by default `herdr-core-launcher':
hc run), which names it and labels it herdr.space/herdr.tab.  With a
prefix argument, pick the MACHINE."
  (interactive
   (list (completing-read "Agent kind: " herdr-core-agent-kinds nil nil
                          nil nil herdr-core-default-agent-kind)
         (and current-prefix-arg
              (completing-read "Machine: " (mapcar (lambda (m) (alist-get 'name m)) (herdr-core-machines))
                               nil t nil nil "local"))))  (cl-check-type kind mixed)
  (cl-check-type machine mixed)

  (herdr-core--check-machine-launch machine)
  (let* ((root (funcall herdr-core-launch-directory-function))
         (name (herdr-core--unique-agent-name
                (funcall herdr-core-agent-name-function root kind)
                (ignore-errors (herdr-core--fetch-agents-sync))))
         (spec `((name . ,name) (dir . ,root) (kind . ,kind) (machine . ,(or machine "local"))
                 (space . ,(herdr-core--project-name root)) (tab . ,name)))
         (window (selected-window)))
    (message "herdr-core: starting %s in %s..." name (abbreviate-file-name root))
    (funcall herdr-core-launch-function spec
             (lambda (address &optional out)
               (when address
                 (message "herdr-core: started %s" name)
                 (1value (run-hook-with-args 'herdr-core-after-launch-functions address out))
                 (when herdr-core-attach-after-launch
                   (when (window-live-p window) (select-window window))
                   (herdr-core--attach-agent `((address . ,address))
                                             nil (herdr-core--display-action 'launch))))))))

;;; Notifications

;; (herdr-core-message-notify :: (function (mixed mixed (or mixed nil)) mixed))
(defun herdr-core-message-notify (title body &optional _address)
  "Show TITLE and BODY in the echo area."  (cl-check-type title mixed)
  (cl-check-type body mixed)

  (message "%s: %s" title body))

;; (herdr-core--terminal-notifier-command :: (function (mixed mixed (or mixed nil)) mixed))
(defun herdr-core--terminal-notifier-command (title body address)
  "Build terminal-notifier arguments for TITLE, BODY and ADDRESS."  (cl-check-type title mixed)
  (cl-check-type body mixed)
  (cl-check-type address mixed)

  `("terminal-notifier" "-title" ,title "-message" ,(if (string-empty-p body) " " body)
    "-activate" "org.gnu.Emacs"
    ,@(and address (list "-execute" (herdr-core--show-agent-command address)))))

;; (herdr-core-system-notify :: (function (mixed mixed (or mixed nil)) mixed))
(defun herdr-core-system-notify (title body &optional address)
  "Show TITLE and BODY as a desktop notification, else `message' them.
With ADDRESS, clicking the notification shows that agent (`herdr-core-show-agent')."  (cl-check-type title mixed)
  (cl-check-type body mixed)
  (cl-check-type address mixed)

  (cond
   ((and (eq system-type 'darwin) (executable-find "terminal-notifier"))
    (make-process
     :name "herdr-core-notify" :noquery t
     :command (herdr-core--terminal-notifier-command title body address)))
   ((eq system-type 'darwin)
    (make-process
     :name "herdr-core-notify" :noquery t
     :command (list "osascript"
                    "-e" "on run argv"
                    "-e" "display notification (item 2 of argv) with title (item 1 of argv)"
                    "-e" "end run"
                    title body)))
   ((and (not noninteractive) (featurep 'dbusbind) (require 'notifications nil t))
    (notifications-notify :title title :body body
                          :actions (and address '("default" "Show agent"))
                          :on-action (and address
                                          (lambda (_id _key) (herdr-core-show-agent address)))))
   (t (herdr-core-message-notify title body))))

;; (herdr-core--agent-in-view-p :: (function (mixed) mixed))
(defun herdr-core--agent-in-view-p (agent)
  "Non-nil when AGENT's buffer is in the selected window of a focused frame."  (cl-check-type agent mixed)

  (and (eq (frame-focus-state) t)
       (equal (buffer-local-value 'herdr-core--attached-address (window-buffer (selected-window)))
              (alist-get 'address agent))))

;; (herdr-core--notify-transition-p :: (function (mixed mixed) mixed))
(defun herdr-core--notify-transition-p (old new)
  "Non-nil if going from status OLD to NEW should notify.
Leaving `working' for `idle' counts as `done'."  (cl-check-type old mixed)
  (cl-check-type new mixed)

  (or (member new herdr-core-notify-statuses)
      (and (equal old "working") (equal new "idle")
           (member "done" herdr-core-notify-statuses))))

;; (herdr-core-notify :: (function (mixed mixed mixed) mixed))
(defun herdr-core-notify (agent old new)
  "Notify (`herdr-core-notify-function') when AGENT enters a status in
`herdr-core-notify-statuses', from OLD to NEW.  Quiet while you are already
looking at the agent's buffer, unless `herdr-core-notify-when-visible'."  (cl-check-type agent mixed)
  (cl-check-type old mixed)
  (cl-check-type new mixed)

  (when (and (herdr-core--notify-transition-p old new)
             (or herdr-core-notify-when-visible (not (herdr-core--agent-in-view-p agent))))
    (let ((blocked (alist-get 'blocked-kind agent)))
      (funcall herdr-core-notify-function
               (format "%s: %s%s" (herdr-core--agent-display-name agent)
                       (if (equal new "idle") "done" new)
                       (if (and blocked (equal new "blocked")) (format " (%s)" blocked) ""))
               (string-join (delq nil (list (alist-get 'machine agent) (alist-get 'msg agent))) " · ")
               (alist-get 'address agent)))))

;; (herdr-core--show-agent-command :: (function (mixed) mixed))
(defun herdr-core--show-agent-command (address)
  "Shell command that makes this Emacs show the agent at ADDRESS."  (cl-check-type address mixed)

  (format "%s -s %s --eval %s"
          (shell-quote-argument (or (executable-find "emacsclient") "emacsclient"))
          (shell-quote-argument (or (bound-and-true-p server-name) "server"))
          (shell-quote-argument (format "(herdr-core-show-agent %S)" address))))

;;; Agent list buffer

;; (herdr-core-column-status :: (function (mixed) mixed))
(defun herdr-core-column-status (agent)
  "Status cell of AGENT: status (and blocked kind), in its face."  (cl-check-type agent mixed)

  (let ((status (alist-get 'status agent))
        (blocked (alist-get 'blocked-kind agent)))
    (propertize (if blocked (format "%s:%s" status blocked) status)
                'face (herdr-core--status-face status))))

;; (herdr-core-column-glyph :: (function (mixed) mixed))
(defun herdr-core-column-glyph (agent)
  "Glyph cell of AGENT."  (cl-check-type agent mixed)

  (let ((status (alist-get 'status agent)))
    (propertize (herdr-core--glyph status) 'face (herdr-core--status-face status))))

;; (herdr-core-column-name :: (function (mixed) mixed))
(defun herdr-core-column-name (agent)
  "Display-name cell of AGENT, clickable."  (cl-check-type agent mixed)

  (propertize (herdr-core--agent-display-name agent)
              'mouse-face 'highlight
              'help-echo "mouse-1: show this agent here"))

;; (herdr-core-column-kind :: (function (mixed) mixed))
(defun herdr-core-column-kind (agent) "Kind cell of AGENT."  (cl-check-type agent mixed)
 (or (alist-get 'kind agent) ""))
;; (herdr-core-column-machine :: (function (mixed) mixed))
(defun herdr-core-column-machine (agent) "Machine cell of AGENT."  (cl-check-type agent mixed)
 (alist-get 'machine agent))
;; (herdr-core-column-space :: (function (mixed) mixed))
(defun herdr-core-column-space (agent) "Space cell of AGENT."  (cl-check-type agent mixed)
 (or (alist-get 'space agent) ""))
;; (herdr-core-column-tab :: (function (mixed) mixed))
(defun herdr-core-column-tab (agent) "Tab cell of AGENT."  (cl-check-type agent mixed)
 (or (alist-get 'tab agent) ""))
;; (herdr-core-column-address :: (function (mixed) mixed))
(defun herdr-core-column-address (agent) "Address cell of AGENT."  (cl-check-type agent mixed)
 (alist-get 'address agent))
;; (herdr-core-column-message :: (function (mixed) mixed))
(defun herdr-core-column-message (agent) "Status message cell of AGENT."  (cl-check-type agent mixed)
 (or (alist-get 'msg agent) ""))

;; (herdr-core-column-cwd :: (function (mixed) mixed))
(defun herdr-core-column-cwd (agent)
  "Working directory cell of AGENT."  (cl-check-type agent mixed)

  (if-let* ((cwd (alist-get 'cwd agent))) (abbreviate-file-name cwd) ""))

;; (herdr-core-column-age :: (function (mixed) mixed))
(defun herdr-core-column-age (agent)
  "Time since AGENT's last status change, as 5s, 3m, 2h or 4d."  (cl-check-type agent mixed)

  (let ((ms (alist-get 'seq agent)))
    (if (or (null ms) (zerop ms)) ""
      (let ((s (truncate (max 0 (- (float-time) (/ ms 1000.0))))))
        (cond ((< s 60) (format "%ds" s))
              ((< s 3600) (format "%dm" (/ s 60)))
              ((< s 86400) (format "%dh" (/ s 3600)))
              (t (format "%dd" (/ s 86400))))))))

;; The list is a `vuistack-table' (a vui.el component) mounted in the
;; buffer.  Its columns are `herdr-core-list-columns', then hidden
;; helper columns the default sort and the narrowing read (attention,
;; changed, machine, space, tab), then, while grouped, the group column.
;; Sort, filters, grouping, expansion, selection (the marks) and paging
;; are the table's state, buffer-local, so a re-render on an hc event
;; keeps them.

;; (herdr-core--table-id :: mixed)
(defconst herdr-core--table-id 'herdr-core-agents
  "The `vuistack-table' id of the agent list.")

;; (herdr-core--helper-columns :: mixed)
(defconst herdr-core--helper-columns '(attention changed machine space tab)
  "Hidden columns after `herdr-core-list-columns', in order.")

;; (herdr-core--status-of-cell :: (function (mixed) mixed))
(defun herdr-core--status-of-cell (cell)
  "The status a status or glyph CELL string shows."  (cl-check-type cell mixed)

  (let ((text (substring-no-properties (format "%s" cell))))
    (or (car (rassoc text herdr-core-status-glyphs))
        (car (split-string text ":")))))

;; (herdr-core--compare-status-cells :: (function (mixed mixed) mixed))
(defun herdr-core--compare-status-cells (a b)
  "Order status or glyph cells A and B by `herdr-core-status-priority'."  (cl-check-type a mixed)
  (cl-check-type b mixed)

  (let ((pa (herdr-core--priority `((status . ,(herdr-core--status-of-cell a)))))
        (pb (herdr-core--priority `((status . ,(herdr-core--status-of-cell b))))))
    (- pa pb)))

;; (herdr-core--age-seconds :: (function (mixed) mixed))
(defun herdr-core--age-seconds (cell)
  "Seconds an age CELL (5s, 3m, 2h, 4d) stands for, or nil."  (cl-check-type cell mixed)

  (let ((text (format "%s" cell)))
    (when (string-match "\\`\\([0-9]+\\)\\([smhd]\\)\\'" text)
      (* (string-to-number (match-string 1 text))
         (pcase (match-string 2 text) ("s" 1) ("m" 60) ("h" 3600) (_ 86400))))))

;; (herdr-core--compare-ages :: (function (mixed mixed) mixed))
(defun herdr-core--compare-ages (a b)
  "Order age cells A and B, youngest first, blanks last."  (cl-check-type a mixed)
  (cl-check-type b mixed)

  (let ((sa (herdr-core--age-seconds a)) (sb (herdr-core--age-seconds b)))
    (cond ((and sa sb) (- sa sb)) (sa -1) (sb 1) (t 0))))

;; (herdr-core--aggregate-attention :: (function (mixed mixed) mixed))
(defun herdr-core--aggregate-attention (_values rows)
  "A group's attention cell: a glyph and count per attention status in ROWS."  (cl-check-type rows mixed)

  (let ((statuses (mapcar (lambda (r) (alist-get 'status (plist-get r :agent))) rows)))
    (string-join
     (delq nil (mapcar (lambda (status)
                         (let ((n (seq-count (lambda (s) (equal s status)) statuses)))
                           (and (> n 0)
                                (propertize (format "%s %d" (herdr-core--glyph status) n)
                                            'face (herdr-core--status-face status)))))
                       herdr-core-attention-statuses))
     " ")))

;; (herdr-core--column-props :: mixed)
(defconst herdr-core--column-props
  '((herdr-core-column-status :sort-fn herdr-core--compare-status-cells
                              :aggregation herdr-core--aggregate-attention)
    (herdr-core-column-glyph :sort-fn herdr-core--compare-status-cells
                             :aggregation herdr-core--aggregate-attention)
    (herdr-core-column-age :sort-fn herdr-core--compare-ages :align right))
  "`vuistack-table' column keys the built-in cell functions add.")

;; (herdr-core--group-get :: mixed)
(defconst herdr-core--group-get #'ignore
  "Getter for the group column; group rows have no regular cell value.")

;; (herdr-core--list-column :: (function (mixed) mixed))
(defun herdr-core--list-column (spec)
  "The `vuistack-table' column of a `herdr-core-list-columns' SPEC."  (cl-check-type spec mixed)

  ;; Elsa does not retain bindings created by pcase-let's pattern expander.
  (pcase-let ((`(,title ,width ,fn . ,rest) spec))
    ;; elsa-disable-next-line
    (append (car rest)
            ;; elsa-disable-next-line
            (list :header title
                  ;; elsa-disable-next-line
                  :get (lambda (row) (or (funcall fn (plist-get row :agent)) "")))
            ;; elsa-disable-next-line
            (and (> width 0) (list :min-width width))
            ;; elsa-disable-next-line
            (cdr (assq fn herdr-core--column-props)))))

;; (herdr-core--helper-index :: (function (mixed) mixed))
(defun herdr-core--helper-index (helper)
  "The column index of HELPER, one of `herdr-core--helper-columns'."  (cl-check-type helper mixed)

  (+ (length herdr-core-list-columns) (seq-position herdr-core--helper-columns helper)))

;; (herdr-core--group-index :: (function () mixed))
(defun herdr-core--group-index ()
  "The column index of the group column."
  (+ (length herdr-core-list-columns) (length herdr-core--helper-columns)))

;; (herdr-core--group-column :: (function (mixed) mixed))
(defun herdr-core--group-column (headers)
  "The group column: a group row shows its header from HEADERS (GROUP -> text)."  (cl-check-type headers mixed)

  (list :header (if (symbolp herdr-core-group-by)
                    (capitalize (format "%s" herdr-core-group-by))
                  "Group")
        :id :herdr-group
        :get herdr-core--group-get
        :grouping-value (lambda (row) (plist-get row :group))
        :format (lambda (group)
                  (if-let* ((text (and group (gethash group headers))))
                      (propertize text 'face 'herdr-core-group-header)
                    ""))
        :disable-sort t :disable-hide t))

;; (herdr-core--table-columns :: (function (mixed) mixed))
(defun herdr-core--table-columns (headers)
  "Every column of the list table; HEADERS as in `herdr-core--group-column'."  (cl-check-type headers mixed)

  (append (mapcar #'herdr-core--list-column herdr-core-list-columns)
          (list (list :header "attention" :key :attention :hidden t)
                (list :header "changed" :key :changed :hidden t :sort-desc-first t)
                (list :header "machine" :key :machine :hidden t)
                (list :header "space" :key :space :hidden t)
                (list :header "tab" :key :tab :hidden t))
          (and herdr-core-group-by (list (herdr-core--group-column headers)))))

;; (herdr-core--default-sort :: (function () mixed))
(defun herdr-core--default-sort ()
  "The table sort standing for `herdr-core-sort-predicate'.
Attention is the multi-sort attention, then most recent change; most
recent is the change column; any other predicate already ordered the
rows, so no sort keeps its order."
  (let ((attention (herdr-core--helper-index 'attention))
        (changed (herdr-core--helper-index 'changed)))
    (pcase herdr-core-sort-predicate
      ('herdr-core-sort-by-attention (list (cons attention nil) (cons changed t)))
      ('herdr-core-sort-by-recent (list (cons changed t))))))

;; (herdr-core--agent-rows :: (function (mixed) mixed))
(defun herdr-core--agent-rows (agents)
  "AGENTS as table rows, in groups when grouped; and the group headers.
Returns (ROWS . HEADERS), HEADERS a hash table GROUP -> header text."  (cl-check-type agents mixed)

  (let ((headers (make-hash-table :test 'equal))
        (rows nil))
    (dolist (group (if herdr-core-group-by (herdr-core-groups agents) (list (cons nil agents))))
      (when herdr-core-group-by
        (puthash (car group) (funcall herdr-core-group-header-function (car group) (cdr group))
                 headers))
      (dolist (a (cdr group))
        (push (list :address (alist-get 'address a) :agent a :group (car group)
                    :attention (herdr-core--priority a) :changed (alist-get 'seq a)
                    :machine (alist-get 'machine a) :space (alist-get 'space a)
                    :tab (alist-get 'tab a))
              rows)))
    (cons (nreverse rows) headers)))

;; (herdr-core--row-agent :: (function (mixed) mixed))
(defun herdr-core--row-agent (row)
  "The agent of table ROW, as known now."  (cl-check-type row mixed)

  (or (herdr-core--find-agent (plist-get row :address)) (plist-get row :agent)))

;; (herdr-core--row-action :: (function (mixed) mixed))
(defun herdr-core--row-action (row)
  "The table's row action: show ROW's agent here."  (cl-check-type row mixed)

  (herdr-core--attach-agent (herdr-core--row-agent row) nil))

;; (herdr-core--list-address :: (function ((or mixed nil)) mixed))
(defun herdr-core--list-address (&optional pos)
  "The agent address of the list line at POS (default point), or nil."  (cl-check-type pos mixed)

  (plist-get (get-text-property (save-excursion (goto-char (or pos (point)))
                                                (line-beginning-position))
                                'vuistack-table-row)
             :address))

(defvar-keymap herdr-core-agents-narrow-map
  "m" #'herdr-core-agents-narrow-machine
  "s" #'herdr-core-agents-narrow-space
  "t" #'herdr-core-agents-narrow-tab
  "f" #'vuistack-table-filter
  "/" #'herdr-core-agents-widen)

(defvar-keymap herdr-core-agents-mode-map
  :parent (make-composed-keymap vuistack-table-mode-map vui-mode-map)
  "RET" #'herdr-core-agents-show
  "<mouse-1>" #'herdr-core-agents-mouse-show
  "a" #'herdr-core-agents-attach
  "o" #'herdr-core-agents-observe
  "r" #'herdr-core-agents-read
  "s" #'herdr-core-agents-send
  "b" #'herdr-core-agents-next-blocked
  "S" #'herdr-core-agents-sort
  "G" #'herdr-core-agents-group
  "m" #'herdr-core-agents-mark
  "u" #'herdr-core-agents-unmark
  "v" #'herdr-core-agents-show-marked
  "i" #'herdr-core-agents-interrupt
  "e" #'herdr-core-agents-rename
  "k" #'herdr-core-agents-kill
  "/" herdr-core-agents-narrow-map
  "c" #'herdr-core-new-agent
  "g" #'herdr-core-agents-refresh
  "?" #'herdr-core-menu
  "n" #'herdr-core-agents-next-line
  "p" #'herdr-core-agents-previous-line)

;; (herdr-core--list-columns :: mixed)
(defvar-local herdr-core--list-columns nil
  "The `herdr-core-list-columns' the table state was made for.")

;; (herdr-core--list-group-by :: mixed)
(defvar-local herdr-core--list-group-by 'unset
  "The `herdr-core-group-by' the table state groups by.")

;; (herdr-core--agents-root :: mixed)
(defvar-local herdr-core--agents-root nil
  "The vui root instance of the list table.")

;; (herdr-core--agents-dirty :: mixed)
(defvar-local herdr-core--agents-dirty nil
  "Non-nil when the agents buffer needs a render before it is next shown.")

(define-derived-mode herdr-core-agents-mode vui-mode "Herdr-Agents"
  "Live list of herdr-core agents on every machine, from `hc events'.
A `vuistack-table': RET or mouse-1 shows the agent (the row action), `a'
attaches afresh with a prefix, `o' watches, `r' reads its screen, `s'
sends a line, `b' jumps to the next blocked agent, `S' sorts (with a
prefix, adds to the multi-sort), `G' groups, `m'/`u' mark and `v' shows
the marked side by side, `/' narrows and filters, `c' starts a new
agent, `g' reconnects.  The table's own keys (`f' filter a column, `F'
clear filters, `x' fold a group, `H'/`V' columns, `|' pin, ...) work too.
A summary line (`herdr-core-list-summary-function') heads the table,
whose rows are striped (`herdr-core-list-table-props').  Under Evil the
keys win in normal and motion states, less
`herdr-core-agents-evil-skip-keys' (`herdr-core-agents-evil-keys').
\\{herdr-core-agents-mode-map}"
  (setq truncate-lines t)
  (1value (setq-local revert-buffer-function (lambda (&rest _) (herdr-core-agents-refresh))))
  ;; The stream outlives this buffer only while `herdr-core-mode' wants it.
  (add-hook 'kill-buffer-hook
            (lambda () (unless (bound-and-true-p herdr-core-mode) (herdr-core-stop)))
            nil t)
  ;; Refreshes while hidden only mark the list dirty; render it when shown.
  (add-hook 'window-buffer-change-functions #'herdr-core--window-buffer-changed nil t)
  (herdr-core--bind-evil-keys))

;; (herdr-core--evil-keys :: (function () mixed))
(defun herdr-core--evil-keys ()
  "The (KEY . BINDING) pairs of the list the Evil states get, as `kbd' strings.
Every printable key and RET of `herdr-core-agents-mode-map' (with the
table's keys under it), the first binding of each, less
`herdr-core-agents-evil-skip-keys'.  Control and mouse keys are left
out: Evil does not take them, and a C-c prefix here would hide the
global one."
  (let (pairs)
    (1value
     (map-keymap
      (lambda (event binding)
        (let ((key (cond ((memq event '(13 return)) "RET")
                         ((and (characterp event) (<= 32 event 126)) (string event)))))
          (when (and key binding (not (assoc key pairs))
                     (not (member key herdr-core-agents-evil-skip-keys)))
            (push (cons key binding) pairs))))
      herdr-core-agents-mode-map))
    (nreverse pairs)))

;; (herdr-core--bind-evil-keys :: (function () mixed))
(defun herdr-core--bind-evil-keys ()
  "Make the list's keys win in this buffer's Evil normal and motion states.
See `herdr-core-agents-evil-keys'.  Nothing happens without Evil."
  (when (and herdr-core-agents-evil-keys (fboundp 'evil-local-set-key))
    (let (keys)
      (setq keys (herdr-core--evil-keys))
      (mapc (lambda (state)
              (mapc (lambda (pair)
                      (evil-local-set-key state (kbd (car pair)) (cdr pair)))
                    keys))
            '(normal motion))
      nil)))

;; (herdr-core--table-seeded-p :: (function () mixed))
(defun herdr-core--table-seeded-p ()
  "Non-nil once the list table has state in this buffer."
  (assoc herdr-core--table-id vuistack-table--table-states))

;; (herdr-core--table-get :: (function (mixed) mixed))
(defun herdr-core--table-get (key)
  "KEY of the list table's state."  (cl-check-type key mixed)

  (plist-get (vuistack-table-state herdr-core--table-id) key))

;; (herdr-core--table-put :: (function (&rest mixed) mixed))
(defun herdr-core--table-put (&rest plist)
  "Set the keys of PLIST in the list table's state."  (cl-check-type plist mixed)

  (1value (cl-loop for (key value) on plist by #'cddr
                   do (vuistack-table--put herdr-core--table-id key value))))

;; (herdr-core--sync-table-state :: (function () mixed))
(defun herdr-core--sync-table-state ()
  "Start the table state afresh when the columns changed; follow the grouping."
  (unless (equal herdr-core--list-columns herdr-core-list-columns)
    (setq herdr-core--list-columns herdr-core-list-columns)
    (1value (vuistack-table-reset-state)))
  (unless (equal herdr-core--list-group-by herdr-core-group-by)
    (setq herdr-core--list-group-by herdr-core-group-by)
    (when (herdr-core--table-seeded-p)
      (herdr-core--table-put :grouping (and herdr-core-group-by (list (herdr-core--group-index)))
                             :expanded t :page 0))))

;; (herdr-core--agents-props :: (function (mixed) mixed))
(defun herdr-core--agents-props (agents)
  "The props of the list table showing AGENTS."  (cl-check-type agents mixed)

  ;; Elsa does not retain bindings created by pcase-let's pattern expander.
  (pcase-let ((`(,rows . ,headers) (herdr-core--agent-rows agents)))
    (list :id herdr-core--table-id
          ;; elsa-disable-next-line
          :columns (herdr-core--table-columns headers)
          ;; elsa-disable-next-line
          :rows rows
          :row-id (lambda (row) (plist-get row :address))
          :action #'herdr-core--row-action
          :enable-row-selection t
          :page-size herdr-core-list-page-size
          :initial-state `(:sort ,(herdr-core--default-sort)
                           :grouping ,(and herdr-core-group-by (list (herdr-core--group-index)))
                           :expanded t)
          :empty (propertize "No agents (c starts one)" 'face 'shadow))))

;; (herdr-core--own-table-props :: mixed)
(defconst herdr-core--own-table-props '(:id :columns :rows :row-id)
  "Table props `herdr-core-list-table-props' cannot replace.")

;; (herdr-core--table-props :: (function (mixed) mixed))
(defun herdr-core--table-props (agents)
  "`herdr-core--agents-props' of AGENTS under `herdr-core-list-table-props'."  (cl-check-type agents mixed)

  (let ((props (herdr-core--agents-props agents)))
    (1value (cl-loop for (key value) on herdr-core-list-table-props by #'cddr
                     unless (memq key herdr-core--own-table-props)
                     do (setq props (plist-put props key value))))
    props))

;; (herdr-core-list-summary :: (function (mixed) mixed))
(defun herdr-core-list-summary (agents)
  "The list's summary line for AGENTS: their count, then each status's.
Statuses come in `herdr-core-status-priority' order (statuses it does
not name last), each in its face: \"5 agents · 1 blocked · 3 working\"."  (cl-check-type agents mixed)

  (let* ((statuses (mapcar (lambda (a) (or (alist-get 'status a) "unknown")) agents))
         (known (mapcar #'car (seq-sort-by #'cdr #'< (copy-sequence herdr-core-status-priority))))
         (order (append known (seq-difference (seq-uniq statuses) known))))
    (string-join
     (cons (format "%d agent%s" (length agents) (if (= (length agents) 1) "" "s"))
           (delq nil (mapcar (lambda (status)
                               (let ((n (seq-count (lambda (s) (equal s status)) statuses)))
                                 (and (> n 0)
                                      (propertize (format "%d %s" n status)
                                                  'face (herdr-core--status-face status)))))
                             order)))
     " · ")))

(vui-defcomponent herdr-core--agents-view (summary table)
  "The agent list: the SUMMARY line (or none) above the `vuistack-table' of TABLE props."
  :render
  (vui-fragment
   (and summary (vui-text summary))
   (and summary (vui-newline))
   (apply #'vui-component 'vuistack-table table)))

;; (herdr-core--agents-view-props :: (function (mixed) mixed))
(defun herdr-core--agents-view-props (agents)
  "The props of the list view showing AGENTS."  (cl-check-type agents mixed)

  (list :summary (and herdr-core-list-summary-function
                      (funcall herdr-core-list-summary-function agents))
        :table (herdr-core--table-props agents)))

;; (herdr-core--goto-address :: (function (mixed (or mixed nil)) mixed))
(defun herdr-core--goto-address (address &optional column)
  "Move to ADDRESS's line (at COLUMN), else the first agent line."  (cl-check-type address mixed)
  (cl-check-type column mixed)

  (1value (goto-char (1value (point-min))))
  (let (found)
    (while (and (not found) (not (eobp)))
      (if (and address (equal (herdr-core--list-address) address))
          (setq found t)
        ;; From a line before the end, `forward-line' always reports 0.
        (1value (forward-line 1))))
    (if found
        (move-to-column (or column 0))
      (1value (goto-char (1value (point-min))))
      (1value (herdr-core--skip-header 1)))))

;; (herdr-core--agents-render :: (function () mixed))
(defun herdr-core--agents-render ()
  "Render the list table from the current agents, keeping point on its agent."
  (setq herdr-core--agents-dirty nil)
  (let ((address (herdr-core--list-address))
        (column (current-column))
        (agents (herdr-core-list)))
    (herdr-core--sync-table-state)
    (setq herdr-core--agents agents)
    (let ((props (herdr-core--agents-view-props agents)))
      (if (and herdr-core--agents-root (eq herdr-core--agents-root (herdr-core--vui-root)))
          (vui-update herdr-core--agents-root props)
        (setq herdr-core--agents-root
              (herdr-core--vui-mount (apply #'vui-component 'herdr-core--agents-view props)
                                     (buffer-name)))))
    (set-buffer-modified-p nil)
    (herdr-core--goto-address address column)))

;; (herdr-core--maybe-render-agents :: (function (mixed) mixed))
(defun herdr-core--maybe-render-agents (buf)
  "Render BUF once if it is dirty and currently displayed in a window."  (cl-check-type buf mixed)

  (when (and (buffer-live-p buf)
             (buffer-local-value 'herdr-core--agents-dirty buf)
             (get-buffer-window buf t))
    (with-current-buffer buf
      (when (derived-mode-p 'herdr-core-agents-mode)
        (herdr-core--agents-render)))))

;; (herdr-core--window-buffer-changed :: (function (mixed) mixed))
(defun herdr-core--window-buffer-changed (window)
  "Render a dirty herdr agents buffer newly displayed in WINDOW.
On `window-buffer-change-functions' buffer-locally, so called with the window."  (cl-check-type window mixed)

  (herdr-core--maybe-render-agents (window-buffer window)))

;; (herdr-core--vui-root-value :: (function (mixed) mixed))
(defun herdr-core--vui-root-value (symbol)
  "The value of VUI root variable SYMBOL."  (cl-check-type symbol mixed)

  (symbol-value symbol))

;; (herdr-core--vui-old-root :: (function () mixed))
(defun herdr-core--vui-old-root ()
  "The mounted root from vui versions that use `vui--root-instance'."
  (when (boundp 'vui--root-instance)
    (herdr-core--vui-root-value 'vui--root-instance)))

;; (herdr-core--vui-root :: (function () mixed))
(defun herdr-core--vui-root ()
  "The vui root instance mounted in this buffer, on any vui.
Newer vui names it `vui--mounted-root', older `vui--root-instance'."
  (cond ((boundp 'vui--mounted-root) (symbol-value 'vui--mounted-root))
        (t (herdr-core--vui-old-root))))

;; (herdr-core--vui-mount :: (function (mixed mixed) mixed))
(defun herdr-core--vui-mount (vnode name)
  "Mount VNODE in buffer NAME without showing it, on any vui.
A vui whose `vui-mount' has no NO-DISPLAY argument shows the buffer, so
the window configuration is restored around it."  (cl-check-type vnode mixed)
  (cl-check-type name mixed)

  (if (>= (or (cdr-safe (func-arity #'vui-mount)) 0) 3)
      (vui-mount vnode name t)
    (save-window-excursion (save-current-buffer (vui-mount vnode name)))))

;; (herdr-core--skip-header :: (function (mixed) mixed))
(defun herdr-core--skip-header (dir)
  "Move off lines without an agent (headers, group rows) in DIR (1 or -1)."  (cl-check-type dir mixed)

  (while (and (not (herdr-core--list-address))
              (zerop (forward-line dir))
              (not (eobp)))))

;; (herdr-core-agents-next-line :: (function ((or mixed nil)) mixed))
(defun herdr-core-agents-next-line (&optional n)
  "Move to the next agent line (N times), skipping headers and group rows."
  (interactive "p")  (cl-check-type n mixed)

  (dotimes (_ (or n 1))
    (let ((here (point)))
      (forward-line 1)
      (herdr-core--skip-header 1)
      (unless (herdr-core--list-address) (goto-char here)))))

;; (herdr-core-agents-previous-line :: (function ((or mixed nil)) mixed))
(defun herdr-core-agents-previous-line (&optional n)
  "Move to the previous agent line (N times), skipping headers and group rows."
  (interactive "p")  (cl-check-type n mixed)

  (dotimes (_ (or n 1))
    (let ((here (point)))
      (forward-line -1)
      (herdr-core--skip-header -1)
      (unless (herdr-core--list-address) (goto-char here)))))

;; (herdr-core--refresh :: (function () mixed))
(defun herdr-core--refresh ()
  "Redraw the list buffer (keeping point), buffer names, read buffers and the mode line."
  (setq herdr-core--refresh-timer nil)
  (when-let* ((buf (get-buffer herdr-core--agents-buffer-name)))
    (with-current-buffer buf
      (when (derived-mode-p 'herdr-core-agents-mode)
        (if (get-buffer-window buf t)
            (herdr-core--agents-render)
          (setq herdr-core--agents-dirty t)))))
  (herdr-core--sync-attach-buffer-names)
  (when herdr-core-read-follow (herdr-core--follow-reads))
  (force-mode-line-update t)
  (run-hooks 'herdr-core-refresh-hook))

;; (herdr-core--schedule-refresh :: (function () mixed))
(defun herdr-core--schedule-refresh ()
  "Redraw soon, once for a burst of events."
  (unless herdr-core--refresh-timer
    (setq herdr-core--refresh-timer
          (run-at-time herdr-core-refresh-delay nil (1value #'herdr-core--refresh)))))

;; (herdr-core-agents-refresh :: (function () mixed))
(defun herdr-core-agents-refresh ()
  "Reconnect for a fresh snapshot, listing what is known meanwhile."
  (interactive)
  (herdr-core-reconnect)
  (herdr-core--agents-render))

;; (herdr-core--agent-at-point :: (function () mixed))
(defun herdr-core--agent-at-point ()
  "Agent alist for the list-buffer row at point."
  (let ((address (herdr-core--list-address)))
    (or (and address (or (herdr-core--find-agent address)
                         (seq-find (lambda (a) (equal (alist-get 'address a) address))
                                   herdr-core--agents)))
        (user-error "No agent on this line"))))

;; (herdr-core--attention-sort-label :: mixed)
(defconst herdr-core--attention-sort-label "attention (default)"
  "Sort choice that restores the `herdr-core-sort-predicate' order.")

;; (herdr-core--agents-redraw :: (function () mixed))
(defun herdr-core--agents-redraw ()
  "Rebuild and print the list buffer."
  (herdr-core--agents-render))

;; (herdr-core--sort-choices :: (function () mixed))
(defun herdr-core--sort-choices ()
  "Column headers `herdr-core-agents-sort' offers, with their indices."
  (append (seq-filter (lambda (c) (not (string-empty-p (car c))))
                      (seq-map-indexed (lambda (spec i) (cons (car spec) i))
                                       herdr-core-list-columns))
          (list (cons "changed" (herdr-core--helper-index 'changed)))))

;; (herdr-core--sort-result :: (function (mixed mixed mixed mixed mixed mixed) mixed))
(defun herdr-core--sort-result (index multi choice current sorts next)
  "Return the sort value for INDEX, MULTI, CHOICE, CURRENT, SORTS and NEXT."
  (cl-check-type index mixed)
  (cl-check-type multi mixed)
  (cl-check-type choice mixed)
  (cl-check-type current mixed)
  (cl-check-type sorts mixed)
  (cl-check-type next mixed)
  (cond ((null index) (herdr-core--default-sort))
        ((not multi) (list next))
        ((null current) (append sorts (list next)))
        ((eq (cdr current) (equal choice "changed"))
         (mapcar (lambda (s) (if (eq s current) next s)) sorts))
        (t (remq current sorts))))

;; (herdr-core-agents-sort :: (function ((or mixed nil)) mixed))
(defun herdr-core-agents-sort (&optional multi)
  "Pick a column to sort by; picking the current one reverses the order.
The attention entry restores the default sort (`herdr-core-sort-predicate').
With prefix MULTI, add the column to the multi-sort (again: reverse it,
a third time: drop it).  The table's state keeps the sort across updates."
  (interactive "P")  (cl-check-type multi mixed)

  (let* ((choices (herdr-core--sort-choices))
         (at (get-text-property (point) 'vuistack-table-column-index))
         (default (car (rassoc at choices)))
         (choice (completing-read (format-prompt "Sort by" default)
                                  (cons herdr-core--attention-sort-label (mapcar #'car choices))
                                  nil t nil nil default))
         (index (cdr (assoc choice choices)))
         (sorts (vuistack-table--sort-list (herdr-core--table-get :sort)))
         (current (assq index sorts))
         (next (and index (cons index (if current (not (cdr current))
                                        (equal choice "changed"))))))
    (herdr-core--table-put
     :page 0
     :sort (herdr-core--sort-result index multi choice current sorts next))
    (herdr-core--agents-redraw)))

;; (herdr-core--read-group-by :: (function () (or symbol nil)))
(defun herdr-core--read-group-by ()
  "Read a list grouping choice, returning nil for the `none' choice."
  (let ((choice (completing-read "Group by: " '("none" "machine" "space" "tab" "kind" "status")
                                 nil t)))
    (unless (equal choice "none") (intern choice))))

;; (herdr-core-agents-group :: (function (mixed) mixed))
(defun herdr-core-agents-group (by)
  "Group this list BY machine, space, tab, kind, status or nothing.
The groups are the table's grouping: `x' folds one, `X' all."
  (interactive (list (herdr-core--read-group-by)))  (cl-check-type by mixed)

  (setq-local herdr-core-group-by by)
  (herdr-core--agents-redraw))

;; (herdr-core--narrow :: (function (mixed mixed) mixed))
(defun herdr-core--narrow (key prompt)
  "Narrow the list to agents whose KEY is one read with PROMPT.
The narrowing is an exact column filter on the table's KEY column."  (cl-check-type key mixed)
  (cl-check-type prompt mixed)

  (let* ((values (delete-dups (delq nil (mapcar (lambda (a) (alist-get key a)) (herdr-core-list)))))
         (here (ignore-errors (alist-get key (herdr-core--agent-at-point))))
         (value (completing-read prompt values nil t nil nil here))
         (narrowing (mapcar #'herdr-core--helper-index '(machine space tab))))
    (herdr-core--table-put
     :page 0
     :column-filters (append (seq-remove (lambda (f) (memq (car f) narrowing))
                                         (herdr-core--table-get :column-filters))
                             (list (cons (herdr-core--helper-index key) (concat "==" value)))))
    (herdr-core--agents-redraw)
    (message "herdr-core: showing %s %s (/ / widens)" key value)))

;; (herdr-core-agents-narrow-machine :: (function () mixed))
(defun herdr-core-agents-narrow-machine ()
  "Show only one machine's agents."
  (interactive)
  (herdr-core--narrow 'machine "Machine: "))

;; (herdr-core-agents-narrow-space :: (function () mixed))
(defun herdr-core-agents-narrow-space ()
  "Show only one space's agents."
  (interactive)
  (herdr-core--narrow 'space "Space: "))

;; (herdr-core-agents-narrow-tab :: (function () mixed))
(defun herdr-core-agents-narrow-tab ()
  "Show only one tab's agents."
  (interactive)
  (herdr-core--narrow 'tab "Tab: "))

;; (herdr-core-agents-widen :: (function () mixed))
(defun herdr-core-agents-widen ()
  "Show every agent again: drop the narrowing and every filter."
  (interactive)
  (herdr-core--table-put :filter nil :column-filters nil :page 0)
  (herdr-core--agents-redraw))

;; (herdr-core-agents-marked :: (function () mixed))
(defun herdr-core-agents-marked ()
  "Addresses of the marked (selected) agents still listed, in marking order."
  (seq-filter #'herdr-core--find-agent (herdr-core--table-get :selected)))

;; (herdr-core--set-marked :: (function (mixed mixed) mixed))
(defun herdr-core--set-marked (address marked)
  "Mark ADDRESS when MARKED, else unmark it; then go to the next agent."  (cl-check-type address mixed)
  (cl-check-type marked mixed)

  (let ((selected (remove address (herdr-core--table-get :selected))))
    (herdr-core--table-put :selected (if marked (append selected (list address)) selected)))
  (herdr-core--agents-redraw)
  (herdr-core-agents-next-line))

;; (herdr-core-agents-mark :: (function () mixed))
(defun herdr-core-agents-mark ()
  "Mark (select) the agent at point for `herdr-core-agents-show-marked'."
  (interactive)
  (herdr-core--set-marked (alist-get 'address (herdr-core--agent-at-point)) t))

;; (herdr-core-agents-unmark :: (function () mixed))
(defun herdr-core-agents-unmark ()
  "Unmark the agent at point."
  (interactive)
  (herdr-core--set-marked (alist-get 'address (herdr-core--agent-at-point)) nil))

;; (herdr-core-agents-show-marked :: (function ((or mixed nil)) mixed))
(defun herdr-core-agents-show-marked (&optional observe)
  "Show the marked agents (else the one at point) side by side.
With prefix OBSERVE, watch only."
  (interactive "P")  (cl-check-type observe mixed)

  (let ((agents (or (delq nil (mapcar #'herdr-core--find-agent (herdr-core-agents-marked)))
                    (list (herdr-core--agent-at-point)))))
    (herdr-core--table-put :selected nil)
    (herdr-core--agents-redraw)
    (herdr-core-show-several agents observe)))

;; (herdr-core-agents-mouse-show :: (function (mixed) mixed))
(defun herdr-core-agents-mouse-show (event)
  "Show the agent on the clicked line (EVENT), in the clicked window."
  (interactive "e")  (cl-check-type event mixed)

  (let ((pos (event-start event)))
    (select-window (posn-window pos))
    (goto-char (posn-point pos))
    (herdr-core-agents-show)))

;; (herdr-core-agents-show :: (function ((or mixed nil)) mixed))
(defun herdr-core-agents-show (&optional reattach)
  "Show the agent at point in this window; with prefix REATTACH, afresh.
Runs the table's row action (`vuistack-table-activate') on a cell."
  (interactive "P")  (cl-check-type reattach mixed)

  (unless (and (not reattach) (vuistack-table-activate))
    (herdr-core--attach-agent (herdr-core--agent-at-point) reattach)))

;; (herdr-core-agents-attach :: (function ((or mixed nil)) mixed))
(defun herdr-core-agents-attach (&optional reattach)
  "Attach to the agent at point in its own buffer, in this window.
With prefix REATTACH, replace an existing buffer with a fresh attach."
  (interactive "P")  (cl-check-type reattach mixed)

  (herdr-core--attach-agent (herdr-core--agent-at-point) reattach))

;; (herdr-core-agents-observe :: (function () mixed))
(defun herdr-core-agents-observe ()
  "Watch the agent at point without typing."
  (interactive)
  (herdr-core--attach-agent (herdr-core--agent-at-point) nil nil t))

;; (herdr-core-agents-read :: (function () mixed))
(defun herdr-core-agents-read ()
  "Show the screen and history of the agent at point."
  (interactive)
  (herdr-core--read (alist-get 'address (herdr-core--agent-at-point))))

;; (herdr-core-agents-send :: (function (mixed) mixed))
(defun herdr-core-agents-send (text)
  "Send TEXT to the agent at point, then Enter."
  (interactive
   (list (read-string (format "Send to %s: "
                              (herdr-core--agent-display-name (herdr-core--agent-at-point))))))  (cl-check-type text mixed)

  (herdr-core--send (herdr-core--agent-at-point) text))

;; (herdr-core-agents-interrupt :: (function () mixed))
(defun herdr-core-agents-interrupt ()
  "Interrupt the agent at point."
  (interactive)
  (herdr-core-interrupt-agent (herdr-core--agent-at-point)))

;; (herdr-core-agents-rename :: (function (mixed) mixed))
(defun herdr-core-agents-rename (title)
  "Set the session TITLE of the agent at point."
  (interactive (list (read-string "Title: " (herdr-core-title (herdr-core--list-address)))))  (cl-check-type title mixed)

  (herdr-core-rename-agent (herdr-core--agent-at-point) title))

;; (herdr-core-agents-kill :: (function () mixed))
(defun herdr-core-agents-kill ()
  "Kill the agent at point, after asking."
  (interactive)
  (herdr-core-kill-agent (herdr-core--agent-at-point)))

;; (herdr-core-agents-next-blocked :: (function () mixed))
(defun herdr-core-agents-next-blocked ()
  "Move to the next blocked agent, wrapping around."
  (interactive)
  (let ((here (line-beginning-position)) first next)
    ;; (var first :: (or int nil))
    ;; (var next :: (or int nil))
    (1value (save-excursion
      (1value (goto-char (1value (point-min))))
      (while (not (eobp))
        (when (equal (alist-get 'status (herdr-core--find-agent (herdr-core--list-address)))
                     "blocked")
          (unless first (setq first (point)))
          (when (and (not next) (> (point) here)) (setq next (point))))
        (1value (forward-line 1)))))
    (if-let* ((position (or next first)))
        (goto-char position)
      (message "No blocked agent"))))

;;;###autoload
;; (herdr-core-agents :: (function () mixed))
(defun herdr-core-agents ()
  "Pop to the live agent list of every machine; it follows `hc events'."
  (interactive)
  (let ((buf (get-buffer-create herdr-core--agents-buffer-name)))
    (with-current-buffer buf
      (unless (derived-mode-p 'herdr-core-agents-mode)
        (1value (herdr-core-agents-mode)))
      (herdr-core-start)
      (herdr-core--agents-render))
    (pop-to-buffer buf (herdr-core--display-action 'list))))

;;; Keymap and transient menu

(defvar-keymap herdr-core-command-map
  :doc "herdr-core commands, under `herdr-core-keymap-prefix'."
  "l" #'herdr-core-agents
  "o" #'herdr-core
  "s" #'herdr-core-switch-agent
  "a" #'herdr-core-attach-agent
  "t" #'herdr-core-attach-terminal
  "A" #'herdr-core-attach-several
  "G" #'herdr-core-attach-group
  "w" #'herdr-core-observe-agent
  "v" #'herdr-core-read-agent
  "SPC" #'herdr-core-last-agent
  "]" #'herdr-core-next-agent
  "[" #'herdr-core-previous-agent
  "." #'herdr-core-next-attention
  "b" #'herdr-core-goto-blocked
  "M" #'herdr-core-switch-machine
  "S" #'herdr-core-switch-space
  "T" #'herdr-core-switch-tab
  "n" #'herdr-core-new-agent
  "r" #'herdr-core-send-region
  "R" #'herdr-core-submit-region
  "k" #'herdr-core-send-keys
  "i" #'herdr-core-interrupt-agent
  "p" #'herdr-core-put-file
  "W" #'herdr-core-wait-agent
  "e" #'herdr-core-rename-agent
  "m" #'herdr-core-menu)

;; `herdr-core-keymap-prefix' may have been set before the map existed.
(when herdr-core-keymap-prefix
  (herdr-core--bind-global herdr-core-keymap-prefix herdr-core-command-map t))

;; (herdr-core--menu-repeat-key :: mixed)
(defvar herdr-core--menu-repeat-key nil
  "Key that runs `herdr-core-menu-repeat-command' from inside `herdr-core-menu'.")

;; (herdr-core--invoking-key :: (function () mixed))
(defun herdr-core--invoking-key ()
  "The key that invoked the current command as a `key-valid-p' string, or nil."
  (let ((ev last-command-event))
    (when (integerp ev)
      (let ((desc (key-description (vector ev))))
        (unless (member desc '("RET" "TAB" "ESC" "C-j" "DEL" "C-g"))
          desc)))))

;; (herdr-core--menu-description :: (function () mixed))
(defun herdr-core--menu-description ()
  "Menu heading with the live blocked count."
  (let ((n (herdr-core-blocked-count)))
    (if (> n 0)
        (format "Herdr  %s" (propertize (format "● %d blocked" n) 'face 'herdr-core-mode-line))
      "Herdr")))

;; (herdr-core--menu-blocked-description :: (function () mixed))
(defun herdr-core--menu-blocked-description ()
  "Menu label for `herdr-core-goto-blocked'."
  (format "Blocked (%d)" (herdr-core-blocked-count)))

;; (herdr-core--menu-mode-description :: (function () mixed))
(defun herdr-core--menu-mode-description ()
  "Menu label for `herdr-core-mode'."
  (format "Events & mode-line (%s)" (if (bound-and-true-p herdr-core-mode) "on" "off")))

;; (herdr-core--repeat-description :: (function () mixed))
(defun herdr-core--repeat-description ()
  "Menu label for `herdr-core-menu-repeat-command'."
  (pcase herdr-core-menu-repeat-command
    ('herdr-core-toggle "Open / hide *herdr-core*")
    ('herdr-core-agents "Open agent list")
    (cmd (format "%s" cmd))))

;; (herdr-core--menu-children :: (function (mixed) mixed))
(defun herdr-core--menu-children (_)
  "Build menu suffixes from `herdr-core-menu-suffixes'; the repeat key wins."
  (let (k specs seen unique)
    (setq k herdr-core--menu-repeat-key)
    (setq specs (append (when k (list (list k (herdr-core--repeat-description)
                                            herdr-core-menu-repeat-command)))
                        (mapcar (lambda (s)
                                  ;; Elsa does not retain bindings created by pcase-let.
                                  (pcase-let ((`(,key ,desc ,cmd) s))
                                    ;; elsa-disable-next-line
                                    (if (stringp desc) (list key desc cmd)
                                      ;; elsa-disable-next-line
                                      (list key cmd :description desc))))
                                herdr-core-menu-suffixes)))
    (setq seen nil)
    (setq unique (seq-filter (lambda (s)
                              (unless (member (car s) seen)
                                (push (car s) seen)))
                            specs))
    (transient-parse-suffixes 'herdr-core-menu unique)))

;;;###autoload (autoload 'herdr-core-menu "herdr-core" nil t)
(transient-define-prefix herdr-core-menu ()
  "herdr-core commands (`herdr-core-menu-suffixes').  Pressing
`herdr-core-menu-key' again runs `herdr-core-menu-repeat-command'."
  [:class transient-column
   :description herdr-core--menu-description
   :setup-children herdr-core--menu-children]
  (interactive)
  (setq herdr-core--menu-repeat-key
        (or herdr-core-menu-key (herdr-core--invoking-key)))
  (transient-setup 'herdr-core-menu))

;;; Global minor mode

;; (herdr-core-mode-line-segment :: (function () mixed))
(defun herdr-core-mode-line-segment ()
  "Mode-line string counting agents in `herdr-core-mode-line-statuses', empty at zero."
  (let ((n (herdr-core-count herdr-core-mode-line-statuses)))
    (if (zerop n) ""
      (propertize (format herdr-core-mode-line-format n)
                  'face 'herdr-core-mode-line
                  'mouse-face 'mode-line-highlight
                  'local-map (make-mode-line-mouse-map 'mouse-1 #'herdr-core-agents)
                  'help-echo (format "%d %s hc agent(s): mouse-1 for the list" n
                                     (string-join herdr-core-mode-line-statuses "/"))))))

;; (herdr-core--mode-line-segment :: (function () mixed))
(defun herdr-core--mode-line-segment ()
  "The mode-line segment (`herdr-core-mode-line-function')."
  (funcall herdr-core-mode-line-function))

;; (herdr-core--mode-line-string :: mixed)
(defconst herdr-core--mode-line-string '(:eval (herdr-core--mode-line-segment)))

;;;###autoload
(define-minor-mode herdr-core-mode
  "Global minor mode owning the hc event stream, the mode-line count and notifications."
  :global t
  :lighter nil
  :group 'herdr-core-notify
  (if herdr-core-mode
      (progn
        (unless (member herdr-core--mode-line-string global-mode-string)
          (setq global-mode-string
                (append (or global-mode-string '("")) (list herdr-core--mode-line-string))))
        (herdr-core-start))
    (setq global-mode-string (delete herdr-core--mode-line-string global-mode-string))
    (unless (get-buffer herdr-core--agents-buffer-name) (herdr-core-stop))
    (force-mode-line-update t)))

(custom-add-to-group 'herdr-core-notify 'herdr-core-mode-hook 'custom-variable)

;;; Control: the list on the left, the agent at its cursor on the right

(defgroup herdr-core-control nil
  "`herdr-core-control': the agent list beside a window that follows its cursor."
  :group 'herdr-core)

;; (herdr-core-control-list-width :: number)
(defcustom herdr-core-control-list-width 0.32
  "Width of the list in `herdr-core-control': a fraction of the frame, or columns."
  :type 'number
  :group 'herdr-core-control)

;; (herdr-core-control-follow :: mixed)
(defcustom herdr-core-control-follow 'attach
  "What the follow window shows for the agent under the list cursor.
`attach' types into it, `observe' watches it, `read' shows its screen and
history (hc read).  Attached buffers are kept, so going back is a swap."
  :type '(choice (const attach) (const observe) (const read))
  :group 'herdr-core-control)

;; (herdr-core-control-debounce :: mixed)
(defcustom herdr-core-control-debounce 0.2
  "Seconds the list cursor must rest on a row before the follow window changes.
Holding a motion key changes it once, where it stops."
  :type 'number
  :group 'herdr-core-control)

;; (herdr-core-control-follow-functions :: mixed)
(defcustom herdr-core-control-follow-functions nil
  "Called with the agent alist each time the follow window shows a new agent."
  :type 'hook
  :group 'herdr-core-control)

;; (herdr-core--follow-window :: mixed)
(defvar-local herdr-core--follow-window nil
  "The window this list buffer's follow mode shows agents in.")
;; (herdr-core--follow-address :: mixed)
(defvar-local herdr-core--follow-address nil
  "The address the follow window shows.")
;; (herdr-core--follow-timer :: mixed)
(defvar-local herdr-core--follow-timer nil
  "Pending follow update.")

;; (herdr-core--follow-window-live :: (function () mixed))
(defun herdr-core--follow-window-live ()
  "This list's follow window, or the window to the right of the list's window."
  (or (and (window-live-p herdr-core--follow-window) herdr-core--follow-window)
      (let (list w)
        (setq list (get-buffer-window (current-buffer)))
        (when list
          (setq w (window-in-direction 'right list))
          (when w (setq herdr-core--follow-window w))))))

;; (herdr-core--follow-show :: (function (mixed mixed) mixed))
(defun herdr-core--follow-show (window agent)
  "Show AGENT in WINDOW the way `herdr-core-control-follow' says; keep focus."  (cl-check-type window mixed)
  (cl-check-type agent mixed)

  (save-selected-window
    (if (eq herdr-core-control-follow (1value 'read))
        (let (address)
          (setq address (alist-get 'address agent))
          (herdr-core--read address t)
          (set-window-buffer window (or (herdr-core--find-read-buffer address)
                                        (get-buffer-create
                                         (herdr-core-buffer-name address "read")))))
      (herdr-core-attach-in-window
       window agent (eq herdr-core-control-follow 'observe)))))

;; (herdr-core--follow-update-now :: (function ((or mixed nil)) mixed))
(defun herdr-core--follow-update-now (force)
  "Update the follow window with FORCE controlling repeat display."  (cl-check-type force mixed)

  (setq herdr-core--follow-timer nil)
  (when-let* ((window (herdr-core--follow-window-live))
              (address (herdr-core--list-address)))
    (unless (and (not force) (equal address herdr-core--follow-address)
                 (window-live-p window))
      (when-let* ((agent (or (herdr-core--find-agent address)
                             (seq-find (lambda (a) (equal (alist-get 'address a) address))
                                       herdr-core--agents))))
        (setq herdr-core--follow-address address)
        (herdr-core--follow-show window agent)
        (run-hook-with-args 'herdr-core-control-follow-functions agent)))))

;; (herdr-core-follow-update :: (function ((or mixed nil)) mixed))
(defun herdr-core-follow-update (&optional force)
  "Show the agent under the list cursor in the follow window.
With FORCE, show it again even when it is already there."
  (interactive (list t))  (cl-check-type force mixed)

  (herdr-core--follow-update-now force))

;; (herdr-core--follow-schedule :: (function () mixed))
(defun herdr-core--follow-schedule ()
  "After a command in the list: show the row's agent once the cursor rests."
  (when herdr-core--follow-timer (cancel-timer herdr-core--follow-timer))
  (let ((buf (current-buffer)))
    (setq herdr-core--follow-timer
          (run-with-idle-timer
           herdr-core-control-debounce nil
           (lambda ()
             (when (buffer-live-p buf)
               (with-current-buffer buf (herdr-core-follow-update))))))))

;; (herdr-core-follow-focus :: (function () mixed))
(defun herdr-core-follow-focus ()
  "Move to the follow window, to type into the agent shown there."
  (interactive)
  (herdr-core-follow-update)
  (when-let* ((w (herdr-core--follow-window-live))) (select-window w)))

(defvar-keymap herdr-core-follow-mode-map
  "TAB" #'herdr-core-follow-focus
  "C-c C-f" #'herdr-core-follow-update)

(define-minor-mode herdr-core-follow-mode
  "In the agent list: the window to its right shows the agent under the cursor.
TAB moves into that window; `herdr-core-control-follow' says how it shows."
  :lighter " Follow"
  :group 'herdr-core-control
  :keymap herdr-core-follow-mode-map
  (if herdr-core-follow-mode
      (add-hook 'post-command-hook #'herdr-core--follow-schedule nil t)
    (remove-hook 'post-command-hook #'herdr-core--follow-schedule t)
    (when herdr-core--follow-timer (1value (cancel-timer herdr-core--follow-timer)))
    (setq herdr-core--follow-timer nil herdr-core--follow-address nil)))

;; A buffer-local minor mode's hook joins no group on its own.
(custom-add-to-group 'herdr-core-control 'herdr-core-follow-mode-hook 'custom-variable)

;;;###autoload
;; (herdr-core-control :: (function () mixed))
(defun herdr-core-control ()
  "The agent list on the left, the agent under its cursor on the right.
Moving the cursor switches the right side (`herdr-core-control-follow');
TAB goes into it.  The list is `herdr-core-agents'."
  (interactive)
  (1value (delete-other-windows))
  (let (list-window width follow)
    (setq list-window (selected-window))
    (setq width (if (eq (type-of herdr-core-control-list-width) 'float)
                    (round (* herdr-core-control-list-width (frame-width)))
                  herdr-core-control-list-width))
    (setq follow (split-window list-window width 'right))
    (herdr-core-agents)
    (1value (set-window-buffer list-window (get-buffer herdr-core--agents-buffer-name)))
    (select-window list-window)
    (with-current-buffer herdr-core--agents-buffer-name
      (setq herdr-core--follow-window follow herdr-core--follow-address nil)
      (herdr-core-follow-mode 1)
      (herdr-core-follow-update))))

(provide 'herdr-core)
;;; herdr-core.el ends here
