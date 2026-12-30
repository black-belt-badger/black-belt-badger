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

# Inject bytes on the third request. A successful response is an otherwise
# valid page, so accepting replacement characters would change the report.
my %responses = (
    'duplicate' => [0, 'duplicate', ''],
    'failed-bad-stdout' => [23, 'bad', "fixture failed"],
    'failed-bad-stderr' => [23, 'page', "bad\xff tail"],
    'failed-empty-stderr' => [23, 'page', ""],
    'success-bad-stdout' => [0, 'bad', ""],
    'success-bad-stderr' => [0, 'page', "bad\xff tail"],
);
my %errors = (
    'failed-bad-stdout' => "GitHub read failed (23): fixture failed",
    'failed-bad-stderr' => "GitHub read failed (23): bad\xef\xbf\xbd tail",
    'failed-empty-stderr' => "GitHub read failed (23): project cards query returned no stderr",
    'success-bad-stdout' => "GitHub read failed: invalid UTF-8 in project cards response",
);

# The stand-in is also used as the executable named gh in an isolated PATH.
if ($0 =~ m{/gh$}) {
    my $dir = $ENV{CASE_DIR};
    my $n = 1 + (-e "$dir/calls" ? scalar(split /\n/, contents("$dir/calls")) : 0);
    open my $log, '>>', "$dir/calls" or die $!;
    print {$log} "$$\n"; close $log or die $!;
    my $mode = $ENV{CASE_MODE};
    if ($n == ($mode eq 'last' ? 4 : 3) && $mode ne 'healthy') {
        if (my $response = $responses{$mode}) {
            my ($code, $stdout, $stderr) = @$response;
            my $page = contents("$ENV{EXAMPLE}/03.json");
            $page =~ s/Check caf/synthetic-private-marker\xff/ or die "missing title"
                if $stdout eq 'bad';
            $page =~ s/"data":/"errors":[], "err\\u006frs":[{"message":"failure"}], "data":/ or die "missing envelope"
                if $stdout eq 'duplicate';
            print $page;
            print STDERR $stderr;
            exit $code;
        }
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
            ($root, $dir, $mode, $sample, ($signal || exists $responses{$mode} || $mode eq 'healthy' || $mode eq 'failure') ? 10 : 1);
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
        my $complete = $mode eq 'healthy' || $mode eq 'success-bad-stderr';
        my $expected = $complete || $mode eq 'last' ? 4 : 3;
        @calls == $expected or die "unexpected request count";
        for (@calls) { die "child $_ still present" if -e "/proc/$_" }
        my $out = contents("$dir/out");
        my $err = contents("$dir/err");
        if ($mode eq 'duplicate') {
            $status == (1 << 8) or die "expected CLI exit 1";
            $out eq "2 issues | {'CLOSED': 1, 'OPEN': 1}\n" or die "unexpected report prefix";
            $err =~ /duplicate key: "errors"/ or die "missing duplicate-key diagnostic: $err";
        } elsif (exists $errors{$mode}) {
            $status == (1 << 8) or die "expected CLI exit 1";
            $out eq "2 issues | {'CLOSED': 1, 'OPEN': 1}\n" or die "unexpected report prefix";
            $err eq "ValueError: $errors{$mode}\n" or die "unexpected diagnostic: $err";
        } elsif ($complete) {
            $status == 0 && $err eq '' && $out eq contents("$sample/report.txt") or die "golden mismatch";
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

check_case($_, 0) for sort keys %responses;
