package placement

import (
	"context"
	"errors"
	"os"
	"testing"
)

func TestParseCgroup(t *testing.T) {
	cases := []struct {
		name          string
		in            string
		session, user bool
	}{
		{"ssh login v2", "0::/user.slice/user-1000.slice/session-12.scope\n", true, false},
		{"user unit v2", "0::/user.slice/user-1000.slice/user@1000.service/app.slice/rsshd.service\n", false, true},
		{"transient unit", "0::/user.slice/user-1000.slice/user@1000.service/app.slice/rsshd-serve.service", false, true},
		{"v1 systemd line", "12:pids:/user.slice\n1:name=systemd:/user.slice/user-1000.slice/session-c3.scope\n", true, false},
		{"container root", "0::/\n", false, false},
		{"v1 controller lines only", "4:memory:/user.slice/user-1000.slice/session-3.scope\n", false, false},
		{"system service", "0::/system.slice/ssh.service", false, false},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			s, u := ParseCgroup(c.in)
			if s != c.session || u != c.user {
				t.Fatalf("ParseCgroup = %v, %v; want %v, %v", s, u, c.session, c.user)
			}
		})
	}
}

func TestParseKillUserProcesses(t *testing.T) {
	cases := []struct {
		in       string
		kill, ok bool
	}{
		{"[Login]\n#KillUserProcesses=no\n", false, false},
		{"[Login]\nKillUserProcesses=yes\n", true, true},
		{"[Login]\nKillUserProcesses = no\n", false, true},
		{"KillUserProcesses=yes\nKillUserProcesses=no\n", false, true},
		{"KillExcludeUsers=root\n", false, false},
	}
	for _, c := range cases {
		kill, ok := ParseKillUserProcesses(c.in)
		if kill != c.kill || ok != c.ok {
			t.Errorf("ParseKillUserProcesses(%q) = %v, %v; want %v, %v", c.in, kill, ok, c.kill, c.ok)
		}
	}
}

type fakeHost struct {
	files  map[string]string
	globs  map[string][]string
	linger string // loginctl output
	mgrErr error
}

func (f fakeHost) host() Host {
	return Host{
		GOOS: "linux", User: "ann",
		ReadFile: func(p string) ([]byte, error) {
			if v, ok := f.files[p]; ok {
				return []byte(v), nil
			}
			return nil, os.ErrNotExist
		},
		Exists: func(p string) bool { _, ok := f.files[p]; return ok },
		Output: func(_ context.Context, name string, args ...string) (string, error) {
			switch name {
			case "loginctl":
				return f.linger, nil
			case "systemctl":
				return "", f.mgrErr
			}
			return "", errors.New("unexpected " + name)
		},
		Glob: func(p string) ([]string, error) { return f.globs[p], nil },
	}
}

const (
	loginCg = "0::/user.slice/user-1000.slice/session-4.scope\n"
	unitCg  = "0::/user.slice/user-1000.slice/user@1000.service/app.slice/rsshd.service\n"
)

func TestDetectDecisions(t *testing.T) {
	kill := map[string][]string{"/etc/systemd/logind.conf.d/*.conf": {"/etc/systemd/logind.conf.d/k.conf"}}
	cases := []struct {
		name                          string
		f                             fakeHost
		tmuxHere, viaManager, survive bool
	}{
		{"login, no linger: tmux from the login",
			fakeHost{files: map[string]string{"/proc/self/cgroup": loginCg}, linger: "Linger=no"}, true, false, true},
		{"login, linger: daemon via the manager",
			fakeHost{files: map[string]string{"/proc/self/cgroup": loginCg, "/var/lib/systemd/linger/ann": ""}},
			false, true, true},
		{"login, linger via loginctl, manager unreachable",
			fakeHost{files: map[string]string{"/proc/self/cgroup": loginCg}, linger: "Linger=yes", mgrErr: errors.New("no bus")},
			false, false, true},
		{"under the manager: nothing to do here",
			fakeHost{files: map[string]string{"/proc/self/cgroup": unitCg}, linger: "Linger=no"}, false, false, true},
		{"KillUserProcesses=yes without linger: nothing survives",
			fakeHost{files: map[string]string{"/proc/self/cgroup": loginCg,
				"/etc/systemd/logind.conf.d/k.conf": "[Login]\nKillUserProcesses=yes\n"}, globs: kill, linger: "Linger=no"},
			true, false, false},
		{"KillUserProcesses=yes with linger",
			fakeHost{files: map[string]string{"/proc/self/cgroup": loginCg, "/var/lib/systemd/linger/ann": "",
				"/etc/systemd/logind.conf.d/k.conf": "[Login]\nKillUserProcesses=yes\n"}, globs: kill},
			false, true, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			w := Detect(context.Background(), c.f.host())
			if w.StartTmuxHere() != c.tmuxHere || w.DaemonViaManager() != c.viaManager || w.Survives() != c.survive {
				t.Fatalf("%+v: tmuxHere=%v viaManager=%v survives=%v; want %v %v %v", w, w.StartTmuxHere(),
					w.DaemonViaManager(), w.Survives(), c.tmuxHere, c.viaManager, c.survive)
			}
		})
	}
}

func TestDetectOffLinux(t *testing.T) {
	h := fakeHost{files: map[string]string{"/proc/self/cgroup": loginCg}}.host()
	h.GOOS = "darwin"
	if w := Detect(context.Background(), h); w != (Where{}) {
		t.Fatalf("Detect on darwin = %+v, want zero", w)
	}
}
