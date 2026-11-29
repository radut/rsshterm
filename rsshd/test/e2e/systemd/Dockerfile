# A systemd host (logind, user managers, sshd) for TestSessionSurvivesLogout: sessions must outlive the SSH login
# with and without linger, with KillUserProcesses=yes and no. Needs --privileged (systemd as PID 1).
FROM ubuntu:24.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends systemd systemd-sysv \
      dbus dbus-user-session libpam-systemd openssh-server tmux procps && rm -rf /var/lib/apt/lists/* \
    && useradd -m -s /bin/bash ann && install -d -m 700 -o ann -g ann /home/ann/.ssh && systemctl enable ssh
COPY key.pub /home/ann/.ssh/authorized_keys
COPY rsshd /usr/bin/rsshd
COPY rsshd.service /usr/lib/systemd/user/rsshd.service
RUN chown ann:ann /home/ann/.ssh/authorized_keys && chmod 600 /home/ann/.ssh/authorized_keys
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
