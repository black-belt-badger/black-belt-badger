#!/usr/bin/perl
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Temp qw(tempdir);
use POSIX qw(setsid WNOHANG);
use Time::HiRes qw(time sleep);

# Adopt any escaped worker so a failed assertion cannot strand a test process.
require 'syscall.ph';
syscall(&SYS_prctl, 36, 1, 0, 0, 0) == 0 or die "PR_SET_CHILD_SUBREAPER: $!";
my $counter = abs_path(shift // die "supply the built counter-smoke");
my $root = tempdir(CLEANUP => 1);
mkdir "$root/bin" or die $!;

sub script {
    my ($name, $body) = @_;
    my $path = "$root/bin/$name";
    open my $fh, '>', $path or die $!;
    print $fh "#!/bin/bash\nset -eu\n", $body;
    close $fh or die $!;
    chmod 0755, $path or die $!;
}

sub contents {
    open my $fh, '<', shift or die $!;
    local $/;
    return <$fh> // '';
}

script 'stack', <<'SH';
if [[ $* == *--local-install-root* ]]; then echo "$ROOT"; fi
SH

script 'counter-smoke', <<'SH';
echo "$$" > "$CASE/owner"
exec "$COUNTER"
SH

script 'curl', <<'SH';
echo "$$" >> "$CASE/workers"
if [[ $MODE == peer ]]; then
  mapfile -t started < "$CASE/workers"
  if [[ ${started[1]:-} == "$$" ]]; then
    echo "synthetic download failure" >&2
    exit 23
  fi
fi
exec sleep 12
SH

# Observe cleanup order as well as the final state.
script 'rm', <<'SH';
for pid in $(cat "$CASE/owner" "$CASE/workers"); do
  if [[ -e /proc/$pid ]]; then echo "$pid" >> "$CASE/early"; fi
done
exec /usr/bin/rm "$@"
SH

sub check {
    my ($mode, $signal) = @_;
    my $dir = "$root/$mode-$signal";
    mkdir $dir or die $!;
    mkdir "$dir/tmp" or die $!;
    my $pid = fork();
    defined $pid or die $!;
    if (!$pid) {
        setsid() != -1 or die $!;
        @ENV{qw(ROOT CASE MODE COUNTER TMPDIR PATH)} =
            ($root, $dir, $mode, $counter, "$dir/tmp", "$root/bin:$ENV{PATH}");
        open STDOUT, '>', "$dir/out" or die $!;
        open STDERR, '>', "$dir/err" or die $!;
        exec './counter/verify.sh'; die $!;
    }
    my $ok = eval {
        my $end = time + 5;
        my $sent = 0;
        my $status;
        while (time < $end) {
            if (!$sent && $signal && -e "$dir/workers" && contents("$dir/workers") =~ /^\d+\n\d+\n$/) {
                kill($signal, $mode eq 'group' ? -$pid : $pid) or die "signal failed";
                $sent = 1;
            }
            if (waitpid($pid, WNOHANG) == $pid) { $status = $?; last }
            sleep 0.01;
        }
        defined $status or die "watchdog expired";
        my $err = contents("$dir/err");
        die "unexpected success" if !$status || contents("$dir/out") =~ /PASS/;
        die "missed cancellation: $err" if $signal && !$sent;
        die "primary failure missing: $err" if !$signal && $err !~ /synthetic download failure/;
        my @workers = split /\n/, contents("$dir/workers");
        @workers == 2 or die "expected two workers";
        die "scratch removed before child exit" if -e "$dir/early";
        die "scratch survived" if glob "$dir/tmp/*";
        waitpid(-1, WNOHANG) == -1 or die "surviving or unreaped child";
        1;
    };
    my $error = $@;
    unless ($ok) {
        kill 'KILL', -$pid;
        if (-e "$dir/workers") {
            for (split /\n/, contents("$dir/workers")) {
                kill 'KILL', $_ if /^\d+$/;
            }
        }
        1 while wait() > 0;
        die "$mode/$signal: $error";
    }
    print "PASS $mode/$signal\n";
}

check('launcher', 'TERM');
check('group', 'TERM');
check('group', 'INT');
check('peer', 0);

# Isolate EXIT status handling from the real toolchain and downloads.
script 'counter-smoke', <<'SH';
if [[ $PRIMARY == 23 ]]; then
  echo "Counter failed" >&2
  exit 23
fi
if grep -qs damaged "$QUINT_TOOLS_DIR/quint-linux-amd64"; then
  asset="$QUINT_TOOLS_DIR/quint-linux-amd64"
  [[ ${DIGEST_CASE:-} != path ]] || asset="$TMPDIR/quint-linux-amd64"
  diagnostic="counter-smoke: user error (Incorrect SHA-256 for quint-linux-amd64 (cache: $asset))"
  case ${DIGEST_CASE:-} in
    before) echo "unrelated primary failure" >&2 ;;
    stdout) echo "unexpected output" ;;
  esac
  echo "$diagnostic" >&2
  if [[ ${DIGEST_CASE:-} == after ]]; then echo "Quint cleanup failed" >&2; fi
  if [[ ${DIGEST_CASE:-} == status ]]; then exit 23; fi
  exit 1
fi
touch "$QUINT_TOOLS_DIR"/{quint-linux-amd64,apalache.tgz}
SH
script 'rm', <<'SH';
if [[ $CLEANUP == 42 ]]; then
  echo "cleanup failed" >&2
  exit 42
fi
exec /usr/bin/rm "$@"
SH

for my $primary (0, 23) {
    for my $cleanup (0, 42) {
        local @ENV{qw(ROOT PRIMARY CLEANUP TMPDIR PATH)} =
            ($root, $primary, $cleanup, $root, "$root/bin:$ENV{PATH}");
        my $status = system('timeout -k 1s 3s ./counter/verify.sh > "$ROOT/out" 2> "$ROOT/err"');
        my $err = contents("$root/err");
        my $expected = $primary || $cleanup;
        die "expected $expected, got $status (wait status): $err" unless $status == ($expected << 8);
        die "primary error lost" if $primary && $err !~ /Counter failed/;
        die "cleanup error lost" if $cleanup && $err !~ /cleanup failed/;
        print "PASS primary $primary, cleanup $cleanup, exit $expected\n";
    }
}


for my $case (qw(before after path stdout status)) {
    local @ENV{qw(ROOT PRIMARY CLEANUP DIGEST_CASE TMPDIR PATH)} =
        ($root, 0, 0, $case, $root, "$root/bin:$ENV{PATH}");
    my $status = system('timeout -k 1s 3s ./counter/verify.sh > "$ROOT/out" 2> "$ROOT/err"');
    die "damaged-cache control accepted $case" if !$status || contents("$root/out") =~ /PASS damaged cache/;
    die "expected launcher rejection for $case" unless $status == (1 << 8);
    die "original diagnostic lost for $case" unless contents("$root/err") =~ /Incorrect SHA-256/;
    print "PASS damaged-cache control rejects $case\n";
}
