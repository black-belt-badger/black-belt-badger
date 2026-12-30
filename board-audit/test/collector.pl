#!/usr/bin/perl
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Temp qw(tempdir);
use POSIX qw(setsid WNOHANG);
use Time::HiRes qw(time sleep);

sub contents {
    open my $f, '<', $_[0] or die "$_[0]: $!";
    local $/;
    return <$f> // '';
}

# The stand-in is also used as the executable named gh in an isolated PATH.
if ($0 =~ m{/gh$}) {
    my $dir = $ENV{CASE_DIR};
    my $n = 1 + (-e "$dir/calls" ? scalar(split /\n/, contents("$dir/calls")) : 0);
    open my $log, '>>', "$dir/calls" or die $!;
    print {$log} "$$\n"; close $log or die $!;
    my $mode = $ENV{CASE_MODE};
    if ($n == ($mode eq 'last' ? 4 : 3) && $mode ne 'healthy') {
        if ($mode eq 'failure') { print STDERR "fixture failed\n"; exit 23 }
        $SIG{TERM} = 'IGNORE' if $mode eq 'resistant';
        if ($mode eq 'eof' || $mode eq 'last') {
            print contents("$ENV{EXAMPLE}/04.json") if $mode eq 'last';
            close STDOUT; close STDERR;
        }
        open my $ready, '>', "$dir/ready" or die $!;
        print {$ready} "$$"; close $ready;
        sleep 20;
        exit 0;
    }
    print STDERR 'x' x 131072;
    print ' ' x 131072, contents(sprintf("%s/%02d.json", $ENV{EXAMPLE}, $n));
    exit 0;
}

my $audit = abs_path(shift // die "supply board-audit path");
my $sample = abs_path('board-audit/example');
my $root = tempdir(CLEANUP => 1);
symlink abs_path($0), "$root/gh" or die $!;
# Adopt any orphan so that an audit which exits without reaping cannot pass.
require 'syscall.ph';
syscall(&SYS_prctl, 36, 1, 0, 0, 0) == 0 or die "PR_SET_CHILD_SUBREAPER: $!";

sub check_case {
    my ($mode, $signal) = @_;
    my $dir = "$root/$mode-$signal";
    mkdir $dir or die $!;
    my $pid = fork(); defined $pid or die $!;
    if ($pid == 0) {
        setsid() != -1 or die $!;
        @ENV{qw(PATH CASE_DIR CASE_MODE EXAMPLE BOARD_AUDIT_GH_TIMEOUT_SECONDS)} =
            ($root, $dir, $mode, $sample, ($signal || $mode eq 'healthy' || $mode eq 'failure') ? 10 : 1);
        open STDOUT, '>', "$dir/out" or die $!;
        open STDERR, '>', "$dir/err" or die $!;
        exec $audit, 'live', "$sample/scope.json"; die $!;
    }
    my $ok = eval {
        my $sent = 0;
        my $end = time + 5;
        my $status;
        while (time < $end) {
            if ($signal && !$sent && -s "$dir/ready") {
                sleep 0.07;
                kill($signal, $pid) == 1 or die "signal delivery";
                $sent = 1;
            }
            if (waitpid($pid, WNOHANG) == $pid) { $status = $?; last }
            sleep 0.01;
        }
        defined $status or die "watchdog expired";
        my @calls = split /\n/, contents("$dir/calls");
        my $expected = $mode eq 'healthy' || $mode eq 'last' ? 4 : 3;
        @calls == $expected or die "unexpected request count";
        for (@calls) { die "child $_ still present" if -e "/proc/$_" }
        my $out = contents("$dir/out");
        my $err = contents("$dir/err");
        if ($mode eq 'healthy') {
            $status == 0 && $out eq contents("$sample/report.txt") or die "golden mismatch";
        } else {
            $status != 0 && $out ne contents("$sample/report.txt") or die "false success";
            if ($signal) { $sent or die "exited before signal" }
            elsif ($mode eq 'failure') { $err =~ /GitHub read failed \(23\): fixture failed/ or die $err }
            else { $err =~ /GitHub read timed out after 1s/ or die $err }
        }
        1;
    };
    my $error = $@;
    unless ($ok) {
        kill 'KILL', -$pid;
        kill 'KILL', $pid if waitpid($pid, WNOHANG) == 0;
        1 while wait() > 0;
        die "$mode/$signal: $error";
    }
    print "$mode/$signal passed\n";
}

check_case('healthy', 0);
check_case('failure', 0);
check_case($_, 0) for qw(cooperative resistant eof);
check_case('cooperative', 'INT');
check_case('resistant', 'TERM');
check_case('eof', 'INT');
check_case('last', 'INT');
