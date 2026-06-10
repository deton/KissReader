#!/usr/bin/perl
#
# KissReader - A Simple RSS Reader.
#
# Run "perldoc kissreader.pl" to show the usage.
#
use strict;

my $DRIVER_NAME = "KissReader";
my $DRIVER_VERSION = "0.7.1+kh1";

# Modules.
use lib "./lib";
use Yuki::RSSReader;
use Getopt::Std;

# Prototypes.
sub VERSION_MESSAGE();

# Handle command-line option.
my %cmd_opt = (
    'd' => 0,   # "debug" flag.
    'u' => 0,   # "update" flag.
    'F' => 0,   # "file" flag.
    'C' => 0,   # "clear" flag.

    # "output dir" option.
    'o' => "./html",

    # "agent" option.
    'a' => "$DRIVER_NAME/$DRIVER_VERSION",

    # "status file" option.
    's' => "_status",

    # "theme dir" option.
    't' => "./theme/default",

    # "expire" option.
    'x' => 0, # days.

    # "proxy" option.
    'y' => "",

    # "timeout" option.
    'T' => 180, # seconds.

    # "duration" option.
    'D' => 30, # minutes.

    # "encoding" option.
    'e' => 'UTF-8',
);

$Getopt::Std::STANDARD_HELP_VERSION = 1;
if (not getopts("duFCs:t:a:o:x:y:T:D:e:", \%cmd_opt)) {
    print "Unknown option.\n";
    exit(1);
}

# Create reader.
my $reader = new Yuki::RSSReader(
    debug => $cmd_opt{d},
    status_file => $cmd_opt{s},
    theme_dir => $cmd_opt{t},
    output_dir => $cmd_opt{o},
    html_prefix => "kiss-",
    encoding => $cmd_opt{e},
    http_proxy => $cmd_opt{y},
    forced_update => $cmd_opt{u},
    agent => $cmd_opt{a},
    timeout => $cmd_opt{T},
    clear_status => $cmd_opt{C},
    duration_minutes => $cmd_opt{D},
    save_rss => $cmd_opt{F},
    # Passed to HTML::Template.
    DRIVER_NAME => $DRIVER_NAME,
    DRIVER_VERSION => $DRIVER_VERSION,
);

# Show current settings.
$reader->show_settings();
if ($reader->{debug}) {
    VERSION_MESSAGE();
}

# Clear status file.
$reader->clear_status_file();

# Duration check.
my $minutes = $reader->check_duration();
if ($minutes) {
    print "Try -D0 option if you couldn't wait.\n";
    exit(2);
}

# Read URL.
my $filename = $ARGV[0];
unless ($filename) {
    print "No filename is given.\n";
    print "Usage: perl kissreader.pl [options] url.txt\n";
    print "To see options: perldoc kissreader.pl\n";
    exit(3);
}

unless (open(FILE, $filename)) {
    print "$!: $filename\n";
    exit(4);
}

while (<FILE>) {
    chomp;
    next if /^#/;
    next if /^$/;
    $reader->addUrl($_);
}
close(FILE);

# Run.
my $site_num = $reader->run();
#sleep(3);
#exit($site_num);
exit(0);

# Show version message. This is called by getopts.
sub VERSION_MESSAGE() {
    print "KissReader Version $DRIVER_VERSION\n";
    print "Copyright (C) 2004 by Hiroshi Yuki.\n";
}
1;

=head1 NAME

KissReader - A Simple RSS Reader.

=head1 SYNOPSYS

    perl kissreader.pl [options] url.txt

=head1 OPTIONS

    --version
        Shows version number.

    -d
        Debug flag. It shows debug information.

    -s status-file-name
        It changes status file name.
        Default is "_status".

    -t theme-dir-name
        Default is "./theme/default".

    -u
        Update flag.
        It forces updating all sites.

    -a user-agent-name
        User agent option.
        It changes user agent name.
        Default is "KissReader/X.X.X".

    -o output-dir-name
        It specifies output directory.
        Default is "./html".

    -F
        Save as file flag.
        Retrieved RSS is saved to output directory as XML file.

    -C
        Clear status file flag.
        Delete status file before any processing.

    -x expire-days
        Expire status info.
        Default is "0" (no expire).

    -y http-proxy
        Sets http proxy.
        Default is "" (no proxy).

    -T seconds
        Sets timeout.
        Default is "180" (3 minutes).

    -D minutes
        Duration time.
        If you run KissReader too often, KissReader just exits.
        (Be gentle to RSS servers...)
        Default is "30" (minutes).
        If you want to skip duration check, try -D0 option.

    -e encoding
        Encoding for output html.
        Default is "UTF-8".

=head1 FILES

=over 4

=item URL FILE

URL file contains URLs you would like to visit.
One URL is in each line.

URL file name is given after options.

=item STATUS FILE

Status file is to save information for each URL of RSS.

Default status file is "_status".
It is changed by "-s" option.

=item OUTPUT DIRECTORY

Converted HTML files and index file are saved into output directory.

Default output directory is "./html".
It is changed by "-o" option.

=back

=head1 AUTHOR

Hiroshi Yuki <hyuki@hyuki.com> http://www.hyuki.com/kissreader/

=head1 LICENSE

Copyright (C) 2004 by Hiroshi Yuki.

This program is free software; you can redistribute it and/or
modify it under the same terms as Perl itself.

=cut
