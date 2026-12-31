#!/usr/bin/perl
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Temp qw(tempdir);
use POSIX qw(setsid WNOHANG);
use Time::HiRes qw(time sleep);

# Adopt any escaped fixture processes so a failing regression can clean up.
require 'syscall.ph';
syscall(&SYS_prctl, 36, 1, 0, 0, 0) == 0 or die "PR_SET_CHILD_SUBREAPER: $!";
my $bin = abs_path(shift // die "supply the built joint-verifier");
my $scratch = tempdir(CLEANUP => 1);
mkdir "$scratch/bin" or die $!;
open my $script, '>', "$scratch/bin/cabal" or die $!;
print {$script} <<'SH';
#!/bin/sh
set -eu
if [ "$1" = user-config ]; then
  mkdir "$CABAL_DIR"
  printf '%s\n' '  url: http://hackage.haskell.org/' > "$CABAL_DIR/config"
  exit 0
fi
[ "$1" = update ]
trap '' TERM
sleep 15 &
child=$!
printf '%s\n' "$$" "$child" > "$WORKERS"
wait "$child"
SH
close $script or die $!;
chmod 0755, "$scratch/bin/cabal" or die $!;

for my $signal (qw(INT TERM)) {
    my $dir = "$scratch/$signal";
    mkdir $dir or die $!;
    my $pid = fork();
    defined $pid or die $!;
    if (!$pid) {
        setsid() != -1 or die $!;
        local $ENV{PATH} = "$scratch/bin:$ENV{PATH}";
        local $ENV{WORKERS} = "$dir/workers";
        open STDOUT, '>', "$dir/out" or die $!;
        open STDERR, '>', "$dir/err" or die $!;
        exec $bin, 'prepare', "$dir/work";
        die $!;
    }
    my @workers;
    my $ok = eval {
        my $end = time + 3;
        while (time < $end) {
            if (open my $fh, '<', "$dir/workers") {
                @workers = <$fh>;
                chomp @workers;
                last if @workers == 2 && !grep { !/^\d+$/ } @workers;
            }
            sleep .01;
        }
        @workers == 2 or die "missing readiness";
        kill $signal, $pid or die "signal delivery failed";
        my $status;
        $end = time + 6;
        while (time < $end) {
            if (waitpid($pid, WNOHANG) == $pid) { $status = $?; last }
            sleep .01;
        }
        die "parent signaled or unbounded" unless defined $status && $status == 256;
        open my $err, '<', "$dir/err" or die $!;
        die "missing cancellation diagnostic" unless grep /Cancelled/, <$err>;
        die "direct child not reaped" if -e "/proc/$workers[0]";
        # An adopted grandchild may be a zombie until this harness reaps it.
        $end = time + 1;
        while (waitpid($workers[1], WNOHANG) == 0 && time < $end) { sleep .01; }
        die "descendant survived" if -e "/proc/$workers[1]";
        die "unexpected receipt" if -e "$dir/work/units.json";
        1;
    };
    my $error = $@;
    unless ($ok) {
        kill 'KILL', $pid if waitpid($pid, WNOHANG) == 0;
        kill 'KILL', grep { /^\d+$/ } @workers;
        1 while wait() > 0;
        die "$signal: $error";
    }
    print "PASS directed $signal stopped owned processes\n";
}
