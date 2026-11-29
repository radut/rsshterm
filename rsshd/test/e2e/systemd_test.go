package e2e

import (
	"bufio"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// TestSessionSurvivesLogout runs rsshd on a real systemd host (a privileged Ubuntu 24.04 container with logind and
// sshd) and checks that a session created over SSH is still there after the login ended and systemd has done what
// it does at logout: stop the user manager without linger, kill the login's scope with KillUserProcesses=yes.
// Opt-in, it needs docker: RSSHD_E2E_SYSTEMD=1 go test ./test/e2e -run SurvivesLogout.
func TestSessionSurvivesLogout(t *testing.T) {
	if os.Getenv("RSSHD_E2E_SYSTEMD") != "1" {
		t.Skip("set RSSHD_E2E_SYSTEMD=1 (needs docker, privileged containers)")
	}
	h := newSystemdHost(t)
	cases := []struct {
		name   string
		unit   bool // systemctl --user enable --now rsshd (else `rsshd rpc` starts the daemon)
		linger bool
		kill   bool // logind KillUserProcesses=yes
	}{
		{"unit without linger", true, false, false},
		{"started by rpc without linger", false, false, false},
		{"started by rpc with linger and KillUserProcesses", false, true, true},
		{"unit with linger and KillUserProcesses", true, true, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			h.reset(t, c.linger, c.kill)
			if c.unit {
				h.ssh(t, "systemctl --user enable --now rsshd")
			}
			id := h.create(t)
			h.waitLoggedOut(t)
			if out := h.ssh(t, "tmux -L rsshd has-session -t =rssh-"+id+" && echo alive"); !strings.Contains(out, "alive") {
				t.Fatalf("session %s did not survive the logout: %s", id, out)
			}
			if !h.listed(t, id) {
				t.Fatalf("session %s missing from rsshd list after the logout", id)
			}
		})
	}
}

type systemdHost struct {
	name, key, port, uid string
}

func newSystemdHost(t *testing.T) *systemdHost {
	t.Helper()
	ctx := t.TempDir()
	run(t, "", "env", "CGO_ENABLED=0", "go", "build", "-o", filepath.Join(ctx, "rsshd"), "../../cmd/rsshd")
	copyFile(t, "systemd/Dockerfile", filepath.Join(ctx, "Dockerfile"))
	copyFile(t, "../../packaging/systemd/rsshd.service", filepath.Join(ctx, "rsshd.service"))
	key := filepath.Join(t.TempDir(), "key")
	run(t, "", "ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key)
	copyFile(t, key+".pub", filepath.Join(ctx, "key.pub"))
	run(t, "", "docker", "build", "-q", "-t", "rsshd-e2e-systemd", ctx)
	h := &systemdHost{name: fmt.Sprintf("rsshd-e2e-systemd-%d", os.Getpid()), key: key}
	run(t, "", "docker", "run", "-d", "--name", h.name, "--privileged", "--cgroupns=private", "--tmpfs", "/run",
		"--tmpfs", "/run/lock", "-p", "127.0.0.1::22", "rsshd-e2e-systemd")
	t.Cleanup(func() { _ = exec.Command("docker", "rm", "-f", h.name).Run() })
	out := run(t, "", "docker", "port", h.name, "22/tcp")
	h.port = strings.TrimSpace(out[strings.LastIndex(out, ":")+1:])
	waitUntil(t, 60*time.Second, "sshd in the container", func() bool {
		return exec.Command("ssh", h.sshArgs("true")...).Run() == nil
	})
	h.uid = strings.TrimSpace(run(t, "", "docker", "exec", h.name, "id", "-u", "ann"))
	return h
}

func (h *systemdHost) sshArgs(cmd string) []string {
	return []string{"-q", "-i", h.key, "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
		"-o", "BatchMode=yes", "-p", h.port, "ann@127.0.0.1", cmd}
}

// ssh runs cmd in a fresh SSH login as ann.
func (h *systemdHost) ssh(t *testing.T, cmd string) string {
	t.Helper()
	out, _ := exec.Command("ssh", h.sshArgs(cmd)...).CombinedOutput()
	return string(out)
}

func (h *systemdHost) root(t *testing.T, script string) {
	t.Helper()
	run(t, "", "docker", "exec", h.name, "sh", "-c", script)
}

// reset ends every process of ann, drops the unit, sets linger and KillUserProcesses.
func (h *systemdHost) reset(t *testing.T, linger, kill bool) {
	t.Helper()
	l := "disable-linger"
	if linger {
		l = "enable-linger"
	}
	k := "no"
	if kill {
		k = "yes"
	}
	h.root(t, "rm -f /home/ann/.config/systemd/user/default.target.wants/rsshd.service; loginctl "+l+" ann; "+
		"mkdir -p /etc/systemd/logind.conf.d; printf '[Login]\\nKillUserProcesses="+k+"\\n' > /etc/systemd/logind.conf.d/e2e.conf; "+
		"systemctl restart systemd-logind; systemctl stop user@"+h.uid+".service 2>/dev/null; pkill -KILL -u ann; true")
	waitUntil(t, 30*time.Second, "ann has no processes", func() bool {
		return exec.Command("docker", "exec", h.name, "pgrep", "-u", "ann").Run() != nil
	})
}

// create makes a session through `rsshd rpc` in its own SSH login, as the app does, and ends that login.
func (h *systemdHost) create(t *testing.T) string {
	t.Helper()
	cmd := exec.Command("ssh", h.sshArgs("rsshd rpc")...)
	in, _ := cmd.StdinPipe()
	outPipe, _ := cmd.StdoutPipe()
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	fmt.Fprintln(in, `{"v":1,"id":1,"op":"create","args":{}}`)
	line, err := bufio.NewReader(outPipe).ReadString('\n')
	_ = in.Close()
	_ = cmd.Wait()
	var r struct {
		OK     bool `json:"ok"`
		Result struct {
			ID string `json:"id"`
		} `json:"result"`
	}
	if err != nil || json.Unmarshal([]byte(line), &r) != nil || !r.OK {
		t.Fatalf("create: %q %v", line, err)
	}
	return r.Result.ID
}

// waitLoggedOut waits until logind has no session of ann left, then past the user manager's stop delay (10s), so
// whatever logout kills is dead.
func (h *systemdHost) waitLoggedOut(t *testing.T) {
	t.Helper()
	waitUntil(t, 30*time.Second, "ann's logins to end", func() bool {
		out, _ := exec.Command("docker", "exec", h.name, "sh", "-c",
			"loginctl list-sessions --no-legend | grep -w ann | grep -v closing").Output()
		return strings.TrimSpace(string(out)) == ""
	})
	time.Sleep(15 * time.Second)
	waitUntil(t, 150*time.Second, "the user manager to finish stopping", func() bool {
		out, _ := exec.Command("docker", "exec", h.name, "systemctl", "is-active", "user@"+h.uid+".service").Output()
		s := strings.TrimSpace(string(out))
		return s != "deactivating" && s != "activating"
	})
}

func (h *systemdHost) listed(t *testing.T, id string) bool {
	t.Helper()
	out := h.ssh(t, `(echo '{"v":1,"id":1,"op":"list","args":{}}'; sleep 2) | rsshd rpc`)
	return strings.Contains(out, `"id":"`+id+`"`)
}

func run(t *testing.T, dir string, name string, args ...string) string {
	t.Helper()
	cmd := exec.Command(name, args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("%s %s: %v\n%s", name, strings.Join(args, " "), err, out)
	}
	return string(out)
}

func copyFile(t *testing.T, from, to string) {
	t.Helper()
	b, err := os.ReadFile(from)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(to, b, 0o644); err != nil {
		t.Fatal(err)
	}
}

func waitUntil(t *testing.T, d time.Duration, what string, cond func() bool) {
	t.Helper()
	for end := time.Now().Add(d); time.Now().Before(end); time.Sleep(500 * time.Millisecond) {
		if cond() {
			return
		}
	}
	t.Fatalf("timed out waiting for %s", what)
}
