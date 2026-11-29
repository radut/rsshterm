// Package placement decides where on a systemd host the daemon and the tmux server must run so the sessions outlive
// the SSH login that started them.
//
// Every process of a user lives in one of two cgroups: the login's session scope (session-N.scope) or the user
// manager (user@UID.service). logind kills a session scope when its login ends if KillUserProcesses=yes, and stops
// the user manager, with everything in it, shortly after the user's last login ends unless the user lingers. So:
//
//   - linger on: the user manager outlives every login; daemon and tmux belong there (safe with KillUserProcesses=yes).
//   - linger off: the user manager dies with the last login; tmux must stay in the login's session scope, which
//     outlives the login when KillUserProcesses=no (the default). A daemon under the user manager (rsshd.service)
//     may run there, as long as it does not start the tmux server itself.
//
// Off Linux, or without systemd, nothing applies and Where is the zero value.
package placement

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
)

// Host is what Detect reads; Local() is the real one, tests use fakes.
type Host struct {
	GOOS     string
	User     string
	ReadFile func(string) ([]byte, error)
	Exists   func(string) bool
	Output   func(ctx context.Context, name string, args ...string) (string, error)
	Glob     func(pattern string) ([]string, error)
}

// Local returns the Host of this process.
func Local() Host {
	user := os.Getenv("USER")
	if user == "" {
		user = strconv.Itoa(os.Getuid())
	}
	return Host{
		GOOS: runtime.GOOS, User: user, ReadFile: os.ReadFile,
		Exists: func(p string) bool { _, err := os.Stat(p); return err == nil },
		Output: func(ctx context.Context, name string, args ...string) (string, error) {
			out, err := exec.CommandContext(ctx, name, args...).CombinedOutput()
			return string(out), err
		},
		Glob: filepath.Glob,
	}
}

// Where is what Detect found about this process and its user.
type Where struct {
	Linger           bool // the user manager outlives the last login
	SessionScope     bool // this process runs in a login's session scope
	UserManager      bool // this process runs under the user manager (user@UID.service)
	ManagerReachable bool // systemctl --user answers (checked only when it matters)
	KillUserProcs    bool // logind.conf sets KillUserProcesses=yes
}

var sessionScopeRE = regexp.MustCompile(`/session-[^/]+\.scope$`)

// Detect looks at /proc/self/cgroup, linger and logind.conf.
func Detect(ctx context.Context, h Host) Where {
	if h.GOOS != "linux" {
		return Where{}
	}
	var w Where
	if b, err := h.ReadFile("/proc/self/cgroup"); err == nil {
		w.SessionScope, w.UserManager = ParseCgroup(string(b))
	}
	w.Linger = Linger(ctx, h)
	w.KillUserProcs = KillUserProcesses(h)
	if w.Linger && w.SessionScope {
		_, err := h.Output(ctx, "systemctl", "--user", "show-environment")
		w.ManagerReachable = err == nil
	}
	return w
}

// ParseCgroup reports whether a /proc/<pid>/cgroup content puts the process in a session scope or under a user
// manager. Only the unified (cgroup v2, "0::") line and the systemd (v1 "name=systemd") line count.
func ParseCgroup(content string) (sessionScope, userManager bool) {
	for _, line := range strings.Split(content, "\n") {
		parts := strings.SplitN(strings.TrimSpace(line), ":", 3)
		if len(parts) != 3 || !((parts[0] == "0" && parts[1] == "") || parts[1] == "name=systemd") {
			continue
		}
		p := parts[2]
		if sessionScopeRE.MatchString(p) {
			sessionScope = true
		}
		if strings.Contains(p, "/user@") {
			userManager = true
		}
	}
	return sessionScope, userManager
}

// Linger reports whether the user lingers: the marker file, else loginctl.
func Linger(ctx context.Context, h Host) bool {
	if h.Exists("/var/lib/systemd/linger/" + h.User) {
		return true
	}
	out, err := h.Output(ctx, "loginctl", "show-user", h.User, "-p", "Linger")
	return err == nil && strings.TrimSpace(out) == "Linger=yes"
}

// KillUserProcesses reads KillUserProcesses from logind.conf and its drop-ins (later files win).
func KillUserProcesses(h Host) bool {
	files := []string{"/usr/lib/systemd/logind.conf.d/*.conf", "/etc/systemd/logind.conf", "/etc/systemd/logind.conf.d/*.conf",
		"/run/systemd/logind.conf.d/*.conf"}
	kill := false
	for _, f := range files {
		paths := []string{f}
		if strings.Contains(f, "*") {
			if h.Glob == nil {
				continue
			}
			paths, _ = h.Glob(f)
		}
		for _, p := range paths {
			b, err := h.ReadFile(p)
			if err != nil {
				continue
			}
			if v, ok := ParseKillUserProcesses(string(b)); ok {
				kill = v
			}
		}
	}
	return kill
}

// ParseKillUserProcesses finds the last KillUserProcesses= in a logind.conf; ok is false when it is not set.
func ParseKillUserProcesses(content string) (kill, ok bool) {
	for _, line := range strings.Split(content, "\n") {
		k, v, found := strings.Cut(strings.TrimSpace(line), "=")
		if !found || strings.TrimSpace(k) != "KillUserProcesses" {
			continue
		}
		switch strings.ToLower(strings.TrimSpace(v)) {
		case "yes", "true", "on", "1":
			kill, ok = true, true
		case "no", "false", "off", "0":
			kill, ok = false, true
		}
	}
	return kill, ok
}

// StartTmuxHere reports whether this process (an SSH login) must start the tmux server itself. Without linger, a
// tmux server the daemon starts under the user manager is killed with it a few seconds after the last logout.
func (w Where) StartTmuxHere() bool { return w.SessionScope && !w.Linger }

// DaemonViaManager reports whether the daemon should be started through the user manager rather than as a child of
// this login: with linger the user manager outlives every login, while the session scope dies with the login when
// KillUserProcesses=yes.
func (w Where) DaemonViaManager() bool { return w.Linger && w.SessionScope && w.ManagerReachable }

// Survives reports whether sessions started from here outlive the SSH login: false only when nothing can keep
// them (KillUserProcesses=yes without linger).
func (w Where) Survives() bool { return w.Linger || !w.KillUserProcs }
