package Yuki::RSSReader;

use strict;

use Encode;
use File::Path;
use Data::Dumper;
use LWP::UserAgent::Determined;
use HTTP::Request::Common;
use HTTP::Status;
use HTML::Template;
use XML::RSS::Parser;
use Digest::MD5 qw(md5_hex);

my $VERSION = "0.7.1";

# Prototypes.
sub show_settings($);
sub clear_status_file($);
sub check_duration($);
sub execute($);
sub retrieve_rss($$);
sub parse_rss($$$);
sub output_html($$);
sub build_index_html($);
sub print_debug($@);
sub print_message($@);
sub print_error($@);
sub load_status($);
sub save_status($);
sub write_a_status($$$$);
sub get_time_string($);
sub scheme_filter($$);
sub sanitize($$);
sub textify($$);
sub _template_filter($);

# Common options that passed to HTML::Template constructor.
my %template_option = (
    die_on_bad_params => 0,
    global_vars => 1,
    filter => \&_template_filter,
);

sub new {
    my ($class, %option) = @_;
    my %form;
    my $self = {
        url_list => [],
        status_file => "./_status",
        clear_status => 0,
        status_file_must_be_saved => 0,
        theme_dir => "./theme/default",
        output_dir => "./html",
        index_file => "index.html",
        user_agent => undef,
        agent => "Yuki_RSSReader/$VERSION",
        html_prefix => "kiss-",
        encoding => "UTF-8",
        http_proxy => "",
        forced_update => 0,
        debug => 0,
        debug_output => "",
        save_rss => 0,
        #
        # $self->{site_status}->{some_url} = {
        #   time => last-updated-time,
        #   last_modified => relative-updated-time,
        #   digest => MD5-digest-of-contents-for-update-check,
        # };
        site_status => {},
        item_status => {},
        #
        duration_minutes => 30,
        timeout => 180,
        expire_days => 0,
        error_rss_list => [],
        #
        imported_keywords => {},
    };

    bless $self, $class;

    # Overrides.
    for (keys %option) {
        $self->{$_} = $option{$_};
        if (/^[A-Z\d_]+_[A-Z\d_]+$/) {
            $self->{imported_keywords}->{$_} = $option{$_};
        }
    }

    return $self;
}

# Show current settings.
sub show_settings($) {
    my ($self) = @_;
    if ($self->{debug}) {
        $self->print_debug("debug mode.");
        $self->print_debug("forced update.") if $self->{forced_update};
        $self->print_debug("Save every RSS as a file.") if $self->{save_rss};
        $self->print_debug("Clear status file.") if $self->{clear_status};
        $self->print_debug("Status file = [$self->{status_file}]");
        $self->print_debug("Theme dir = [$self->{theme_dir}]");
        $self->print_debug("Output dir = [$self->{output_dir}]");
        $self->print_debug("Index file = [$self->{output_dir}/$self->{index_file}]");
        $self->print_debug("User agent = [$self->{agent}]");
        $self->print_debug("Expire days = [$self->{expire_days}]");
        $self->print_debug("Proxy = [$self->{http_proxy}]");
        $self->print_debug("Timeout seconds = [$self->{timeout}]");
        $self->print_debug("Duration minutes = [$self->{duration_minutes}]");
        $self->print_debug("VERSION = [$VERSION]");
    }
}

# Clear status file.
sub clear_status_file($) {
    my ($self) = @_;
    if ($self->{clear_status}) {
        $self->print_debug("Clear $self->{status_file}.");
        unlink($self->{status_file});
    }
}

# Duration check.
sub check_duration($) {
    my ($self) = @_;
    if ($self->{duration_minutes}) {
        if (not $self->{forced_update}) {
            my $update_minutes_ago = int(60 * 24 * -M($self->{status_file}));
            my $must_wait_minutes = $self->{duration_minutes} - $update_minutes_ago;
            if (-e($self->{status_file}) and $must_wait_minutes > 0) {
                $self->print_debug("$self->{status_file} is updated ", $update_minutes_ago, " minutes ago.");
                $self->print_message("You execute too often. Please wait $must_wait_minutes minutes more.");
                return $must_wait_minutes;
            }
        }
    }
    return 0;
}

# Add URL.
sub addUrl($@) {
    my ($self, @url) = @_;
    push(@{$self->{url_list}}, @url);
}

# Read and output.
sub run($) {
    my ($self) = @_;
    $self->load_status();
    my $site_num = $self->execute();
    $self->save_status();
    return $site_num;
}

# Read and output.
sub execute($) {
    my ($self) = @_;
    my @channel;

    # Create user agent.
    $self->{user_agent} = LWP::UserAgent::Determined->new(
        agent => $self->{agent},
        timeout => $self->{timeout},
    );

    # Setup proxy.
    $self->{user_agent}->env_proxy;
    if ($self->{http_proxy}) {
        $self->print_debug("execute: proxy = $self->{http_proxy}");
        $self->{user_agent}->proxy('http', $self->{http_proxy});
    }

    # Read RSS.
    my $total = scalar(@{$self->{url_list}});
    my $nth = 0;
    for my $url (@{$self->{url_list}}) {
        $nth++;

        # Read.
        $self->print_message("Reading ($nth/$total) $url");
        my $rss = $self->retrieve_rss($url);
        next unless $rss;

        # Parse.
        my $channel = $self->parse_rss($url, $rss);
        if ($channel) {
            $channel->{rss} = $url;
            push(@channel, $channel);
        }
    }

    # Output.
    my $site_num = 0;
    $site_num = $self->output_html(\@channel);
    $self->print_message("Updated sites: $site_num.");

    if ($site_num) {
        $self->build_index_html();
    }

    return $site_num;
}

# Retrive RSS.
sub retrieve_rss($$) {
    my ($self, $url) = @_;
    my ($request, $response);

    # Get last_modified of the URL.
    my $last_modified = $self->{site_status}->{$url}->{last_modified};

    # If 'last_modified' is not saved, use 'time' instead.
    unless ($last_modified) {
        $last_modified = $self->{site_status}->{$url}->{time};
    }

    # Use if-modified-since.
    $request = HTTP::Request::Common::GET($url);
    if ($self->{forced_update}) {
        $self->print_debug("retrieve_rss: force update, if-modified-since is not used.");
    } elsif ($last_modified) {
        $self->print_debug("retrieve_rss: if-modified-since($last_modified).");
        $request->if_modified_since($last_modified);
    }

    # Request content.
    $self->print_debug("retrieve_rss: HTTP GET: $url.");
    $response = $self->{user_agent}->request($request);

    # Check error.
    if ($response->is_error()) {
        my $msg = "Error response: " . $response->status_line;
        $self->print_message($msg);
        push(@{$self->{error_rss_list}}, { ERROR_RSS => $url, ERROR_TYPE => 'network', ERROR_MESSAGE => $msg });
        # $self->hook_error($url, $msg);
        return undef;
    }

    # Check not modified.
    if ($response->code() == RC_NOT_MODIFIED) {
        $self->print_debug("retrieve_rss: Not modified.");
        # $self->hook_not_modified($url);
        return undef;
    }

    # Check error.
    if ($response->is_error()) {
        my $msg = "Error response: " . $response->status_line;
        $self->print_message($msg);
        push(@{$self->{error_rss_list}}, { ERROR_RSS => $url, ERROR_TYPE => 'network', ERROR_MESSAGE => $msg });
        # $self->hook_error($url, $msg);
        return undef;
    }

    # Check others.
    if (not $response->is_success()) {
        my $msg = "Unexpected response: " . $response->status_line;
        $self->print_message($msg);
        push(@{$self->{error_rss_list}}, { ERROR_RSS => $url, ERROR_TYPE => 'network', ERROR_MESSAGE => $msg });
        # $self->hook_error($url, $msg);
        return undef;
    }

    my $content = $response->content();

    # Save as file.
    if ($self->{save_rss}) {
        my $id = md5_hex($url);
        my $file = "$self->{output_dir}/$self->{html_prefix}$id.xml";
        $self->print_debug("retrieve_rss: Save $file.");
        open(FILE, "> $file") or $self->print_debug("retrieve_rss: $file: $!");
        binmode(FILE);
        print FILE $content;
        close(FILE);
        # $self->hook_save_rss($url, $content);
    }

    # Empty check.
    unless ($content) {
        my $msg = "Empty content.";
        $self->print_message($msg);
        push(@{$self->{error_rss_list}}, { ERROR_RSS => $url, ERROR_TYPE => 'network', ERROR_MESSAGE => $msg });
        # $self->hook_error($url, $msg);
        return undef;
    }

    # Check if modified.
    my $digest_calculated = md5_hex($content);

    # Check if digest differs.
    if (not $self->{forced_update}) {
        if ($self->{site_status}->{$url}->{digest} eq $digest_calculated) {
            $self->print_debug("retrieve_rss: $url is not modified (digest check).");
            # $self->hook_not_modified($url);
            return undef;
        }
    }

    # Update SITE info.
    $self->{site_status}->{$url} = {
        time => 0 + time,
        last_modified => 0 + $response->last_modified(),
        digest => $digest_calculated,
    };
    $self->{status_file_must_be_saved} = 1;

    return $content;
}

# Parse RSS.
sub parse_rss($$$) {
    my ($self, $url, $content) = @_;

    # Parser.
    my $parser = new XML::RSS::Parser;

    # Parse it.
    my $feed = eval { $parser->parse($content) };
    if ($@) {
        my $msg = $@;
        $msg =~ s/\n//gs;
        $msg =~ s/^(.*) at .*$/$1./;
        $self->print_message("Parse error: $msg");
        push(@{$self->{error_rss_list}}, {
            ERROR_RSS => $url,
            ERROR_TYPE => 'parse',
            ERROR_MESSAGE => $msg,
        });
        # $self->hook_error($url, $msg);
        return undef;
    }

    # Channel's title, link, description.
    my ($title, $link, $description);
    if ($feed->channel && $feed->channel->children) {
        for my $e ($feed->channel->children) {
            # $self->print_debug("parse_rss: channel: name = ", encode('Shift_JIS', $e->name));
            # $self->print_debug("parse_rss: chennel: value = ", encode('Shift_JIS', $e->value));
            if ($e->name() =~ /\btitle$/) {
                $title = $e->value();
            } elsif ($e->name() =~ /\blink$/ && $e->value() =~ /.+/) {
                $link = $e->value();
            #} elsif ($e->name() =~ /\bid$/ && $e->value() =~ /.+/) {
            #    $link = $e->value();
            } elsif ($e->name() =~ /\bdescription$/) {
                $description = $e->value();
            } elsif ($e->name() =~ /\bsummary$/) {
                $description = $e->value();
            }
        }
    }

    # Result.
    my $hash = {
        channel => {
            title => encode($self->{encoding}, $title),
            link => encode($self->{encoding}, $link),
            description => encode($self->{encoding}, $description),
        },
        feed => $feed,
        # parser => $parser,
        item => [],
        item_count => 0,
    };

    # Each item.
    my @item_list;
    if ($feed->items) {
        foreach my $item ($feed->items) {
            next unless $item->children;
            my %item;
            for my $e ($item->children) {
                # $self->print_debug("parse_rss: item: name = ", encode('Shift_JIS', $e->name));
                # $self->print_debug("parse_rss: item: value = ", encode('Shift_JIS', $e->value));
                if ($e->name =~ /\b(title|link|description|encoded|date)$/) {
                    my ($name, $value) = ($1, $e->value);
                    if ($e->name eq 'http://www.w3.org/2005/Atom/link') {
                        my $attrs = $e->attributes();
                        $value = $attrs->{'href'};
                    }
                    # ignore <xhtml:link href="URL" /> after <link>URL</link>
                    elsif ($name eq 'link' && length($value) == 0) {
                        next;
                    }
                    if ($name eq 'link') {
                        $value = $self->scheme_filter($value);
                    }
                    $item{$1} = encode($self->{encoding}, $value);
                #} elsif ($e->name() =~ /\bid$/ && $e->value() =~ /.+/) {
                #    my $value = $self->scheme_filter($e->value);
                #    $item{'link'} = encode($self->{encoding}, $value);
                } elsif ($e->name() =~ /\b(summary|content)$/) {
                    $item{'description'} = encode($self->{encoding}, $e->value);
                } elsif ($e->name() =~ /\b(pubDate|published)$/) {
                    $item{'date'} = encode($self->{encoding}, $e->value);
                }
            }
            push(@item_list, \%item);
        }
    }

    $hash->{item} = \@item_list;
    $hash->{item_count} = $feed->item_count;

    return $hash;
}

# Output session file.
sub output_html($$) {
    my ($self, $chref) = @_;

    # No channel.
    unless ($chref or @$chref) {
        return 0;
    }

    # Create template.
    my $template_session = HTML::Template->new(
        filename => "$self->{theme_dir}/session.txt",
        %template_option,
    );

    # Contents.
    my @site_list = ();
    foreach my $c (@{$chref}) {
        my $site = {
            SITE_ID => md5_hex($c->{channel}->{link}),
            SITE_TITLE => $self->textify($self->sanitize($c->{channel}->{title})),
            SITE_LINK => $self->sanitize($c->{channel}->{link}),
            SITE_DESCRIPTION => $self->sanitize($c->{channel}->{description}),
            SITE_RSS => $self->sanitize($c->{rss}),
            ITEM_LIST => undef,
            ITEM_NUM => 0,
        };

        # Items.
        my @item_list = ();
        for my $i (@{$c->{item}}) {
            my $item_url = $i->{link};
            my $item = {
                ITEM_ID => md5_hex($item_url),
                ITEM_TITLE => $self->textify($self->sanitize($i->{title})),
                ITEM_LINK => $self->sanitize($item_url),
                ITEM_DATE => $self->sanitize($i->{date}),
                ITEM_DESCRIPTION => $self->textify($self->sanitize($i->{description})),
                ITEM_ENCODED => $self->textify($self->sanitize($i->{encoded})),
            };

            # Content.
            my $content = "";
            if ($item->{ITEM_ENCODED}) {
                $content = $item->{ITEM_ENCODED};
            } elsif ($item->{ITEM_DESCRIPTION}) {
                $content = $item->{ITEM_DESCRIPTION};
            }
            $item->{ITEM_CONTENT} = $content;

            # ignore advertisement ITEM
            #next if ($item->{ITEM_TITLE} =~ /^AD:/);
            #next if ($item->{ITEM_TITLE} =~ /^PR:/);
            #next if ($item->{ITEM_TITLE} =~ /^\[PR\] /);

            # Is ITEM updated?
            my $item_digest = md5_hex($i->{title} . $i->{date} . $i->{description} . $i->{encoded});
            if (
                not $self->{item_status}->{$item_url}                             # First time.
                or $self->{item_status}->{$item_url}->{digest} ne $item_digest    # Different ITEM.
                or $self->{forced_update}
                ) {

                $self->print_debug("output_html: $item_url is updated.");

                # $self->print_debug("output_html:   item_digest = $item_digest");
                # $self->print_debug("output_html: status_digest = $self->{item_status}->{$item_url}->{digest}");

                # Yes.
                push(@item_list, $item);

                # Update ITEM info.
                $self->{item_status}->{$item_url} = {
                    digest => $item_digest,
                    time => 0 + time,
                    last_modified => 0,
                };
                $self->{status_file_must_be_saved} = 1;
            }
        }

        # If updated items exist, the site is updated.
        if (@item_list) {
            $site->{ITEM_LIST} = \@item_list;
            $site->{ITEM_NUM} = 0 + @item_list;
            push(@site_list, $site);
        }
    }

    # Create file and update index file.
    my $filename = $self->{html_prefix} . $self->get_time_string() . ".html";
    my $html_title = "?";
    if ($filename =~ /^$self->{html_prefix}(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})\.html$/) {
        my ($html, $year, $mon, $day, $hour, $min, $sec) = ($&, $1, $2, $3, $4, $5, $6);
        $html_title = "$year-$mon-$day $hour:$min:$sec";
    }
    my $outfile = "$self->{output_dir}/$filename";
    $self->print_debug("output_html: outfile = $outfile.");

    my $site_num = 0 + @site_list;

    # Setup parameters.
    $template_session->param(
        HTML_TITLE => $html_title,
        HTML_DATE => $html_title,
        HTML_ENCODING => $self->{encoding},
        VERSION_NUMBER => $VERSION,
        SITE_NUM => $site_num,
        ERROR_RSS_NUM => 0 + @{$self->{error_rss_list}},
        DEBUG_OUTPUT => $self->{debug_output},
        DO_SESSION => 1,
        %{$self->{imported_keywords}},
    );

    # Updated site?
    if (@site_list) {
        $template_session->param(
            SITE_LIST => \@site_list,
        );
    }

    # Error?
    if (@{$self->{error_rss_list}}) {
        $template_session->param(
            ERROR_RSS_LIST => $self->{error_rss_list},
        );
    }

    mkpath($self->{output_dir});

    # Output session file.
    if ($site_num) {
        if (not open(FILE, "> $outfile")) {
            $self->print_error("output_html: $!: $outfile");
            return 0;
        }
        print FILE $template_session->output;
        close(FILE);
    }

    return $site_num;
}

# Build index.html
sub build_index_html($) {
    my ($self) = @_;
    # files.
    if (not opendir(DIR, $self->{output_dir})) {
        $self->print_error("build_index_html: $!: $self->{output_dir}");
        return;
    }
    my @files;
    for my $file (readdir(DIR)) {
        # $self->print_debug("build_index_html: file = [$file]");
        if ($file =~ /^($self->{html_prefix}\d{4}\d{2}\d{2}\d{2}\d{2}\d{2}\.html)$/) {
            push(@files, {
                filename => $file,
                filesize => -s("$self->{output_dir}/$file"),
            });
        }
    }
    closedir(DIR);

    # Output index.
    my $template_index = HTML::Template->new(
        filename => "$self->{theme_dir}/index.txt",
        %template_option,
    );
    my @html_list;
    for my $ref (sort { $b->{filename} cmp $a->{filename} } @files) {
        if ($ref->{filename} =~ /^$self->{html_prefix}(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})\.html$/) {
            my ($year, $mon, $day, $hour, $min, $sec) = ($1, $2, $3, $4, $5, $6);
            push(@html_list,
                {
                    HTML_TITLE => "$year-$mon-$day $hour:$min:$sec",
                    HTML_DATE => "$year-$mon-$day $hour:$min:$sec",
                    HTML_LINK => $ref->{filename},
                    HTML_SIZE => $ref->{filesize},
                }
            );
        }
    }
    $template_index->param(
        HTML_TITLE => 'Index',
        HTML_LIST => \@html_list,
        HTML_ENCODING => $self->{encoding},
        VERSION_NUMBER => $VERSION,
        DEBUG_OUTPUT => $self->{debug_output},
        DO_INDEX => 1,
        %{$self->{imported_keywords}},
    );

    my $index_file = "$self->{output_dir}/$self->{index_file}";
    if (not open(FILE, "> $index_file")) {
        $self->print_error("build_index_html: $!: $index_file");
        return;
    }
    print FILE $template_index->output;
    close(FILE);

    $self->print_message("$index_file is created.");
}

# Debug print.
sub print_debug($@) {
    my ($self, @args) = @_;
    if ($self->{debug}) {
        my $msg = "DEBUG: " . join('', @args) . "\n";
        print $msg;
        $self->{debug_output} .= $msg;
    }
}

# Print message.
sub print_message($@) {
    my ($self, @args) = @_;
    my $msg = join('', @args) . "\n";
    print $msg;
    if ($self->{debug}) {
        $self->{debug_output} .= $msg;
    }
}

# Print error.
sub print_error($@) {
    my ($self, @args) = @_;
    $self->print_message("ERROR: ", @args);
}

# Convert <TMPL_xxx NAME=yyy> to <xxx yyy>.
sub _template_filter($) {
    my $text_ref = shift;
    $$text_ref =~ s#<IF\s+(NAME=)?([A-Z\d_]+)>#<TMPL_IF NAME=$2>#g;
    $$text_ref =~ s#<UNLESS\s+(NAME=)?([A-Z\d_]+)>#<TMPL_UNLESS NAME=$2>#g;
    $$text_ref =~ s#<ELSE>#<TMPL_ELSE>#g;
    $$text_ref =~ s#</IF>#</TMPL_IF>#g;
    $$text_ref =~ s#</UNLESS>#</TMPL_UNLESS>#g;
    $$text_ref =~ s#<INCLUDE\s+(NAME=)?([^>]+)>#<TMPL_INCLUDE NAME=$2>#g;
    $$text_ref =~ s#<LOOP\s+(NAME=)?([A-Z\d_]+)>#<TMPL_LOOP NAME=$2>#g;
    $$text_ref =~ s#</LOOP>#</TMPL_LOOP>#g;
    $$text_ref =~ s#<([A-Z\d_]+_[A-Z\d_]+)>#my $name = $1; ($name =~ /^TMPL_/) ? "<$name>" : "<TMPL_VAR NAME=$name>"#ge;
}

# Load status file into $self->{site_status} and $self->{item_status}.
sub load_status($) {
    my ($self) = @_;
    # Open status file.
    if (not open(FILE, $self->{status_file})) {
        $self->print_debug("load_status: $!: $self->{status_file}.");
        return;
    }

    my $expire_time = time + $self->{expire_days} * 24 * 60 * 60;
    while (<FILE>) {
        chomp;
        if (/^(site|item),T=(\d*),L=(\d*),D=([\da-fA-F]*),U=(.*)/) {
            my ($type, $time, $last_modified, $digest, $url) = ($1, $2, $3, $4, $5);

            # Expire check.
            if ($self->{expire_days} and $expire_time < $time) {
                $self->print_debug("load_status: expire $type: $url");
                next;
            }

            # Load.
            my $hash = {
                time => 0 + $time,
                last_modified => 0 + $last_modified,
                digest => $digest,
            };
            if ($type eq 'site') {
                $self->{site_status}->{$url} = $hash;
            } else {
                $self->{item_status}->{$url} = $hash;
            }
        }
    }
    close(FILE);
}

# Save $self->{site_status} and $self->{item_status}.
sub save_status($) {
    my ($self) = @_;
    if ($self->{status_file_must_be_saved}) {
        $self->print_debug("save_status: update $self->{status_file}.");
        if (not open(FILE, "> $self->{status_file}")) {
            $self->print_error("save_status: $!: $self->{status_file}.");
            return;
        }
        for my $url (sort keys %{$self->{site_status}}) {
            $self->write_a_status($url, 'site', $self->{site_status});
        }
        for my $url (sort keys %{$self->{item_status}}) {
            $self->write_a_status($url, 'item', $self->{item_status});
        }
        close(FILE);
    }
}

# Write one line to status file.
sub write_a_status($$$$) {
    my ($self, $url, $type, $hashref) = @_;
    print FILE $type;
    print FILE ",T=", 0 + $hashref->{$url}->{time};
    print FILE ",L=", 0 + $hashref->{$url}->{last_modified};
    print FILE ",D=", $hashref->{$url}->{digest};
    print FILE ",U=", $url;
    print FILE "\n";
}

# Get "YYYYMMDDhhmmss" for now.
sub get_time_string($) {
    my ($self) = @_;
    my (@week) = qw(Sun Mon Tue Wed Thu Fri Sat);
    my ($sec, $min, $hour, $day, $mon, $year, $weekday) = localtime(time);
    $year += 1900;
    $mon++;
    $mon = "0$mon" if $mon < 10;
    $day = "0$day" if $day < 10;
    $hour = "0$hour" if $hour < 10;
    $min = "0$min" if $min < 10;
    $sec = "0$sec" if $sec < 10;
    $weekday = $week[$weekday];
    return "$year$mon$day$hour$min$sec";
}

# Only http:, https: and ftp: schemes are allowed for <url> and <link>
sub scheme_filter($$) {
    my ($self, $link) = @_;
    $link =~ s/\n//g;
    if ($link =~ /^(http|https|ftp):/) {
        return $link;
    } else {
        $self->print_message("This scheme is not allowed: $link");
        return "";
    }
}

# Escape.
sub sanitize($$) {
    my ($self, $s) = @_;
    $s =~ s/&/&amp;/g;
    $s =~ s/</&lt;/g;
    $s =~ s/>/&gt;/g;
    return $s;
}

# Convert sanitized content to readable and safe HTML.
sub textify($$) {
    my ($self, $content) = @_;
    my $list;

    # Special <h1>...<h6>
    $content =~ s(&lt;(h\d)\b.*?&gt;)(<div class="item_header">)gis;
    $content =~ s(&lt;/(h\d)\b.*?&gt;)(</div>)gis;

    # Special <img>
    $content =~ s(&lt;img\d\b.*?&gt;)([image])gis;

    # Restore tag but attr is removed.
    $list = "(b|i|tt|s|pre|p|li|ul|ol|dl|dt|dd|table|td|th|tr|br|blockquote)";
    $content =~ s(&lt;$list\b.*?&gt;)(<$1>)gis;
    $content =~ s(&lt;/$list\b.*?&gt;)(</$1>)gis;

    # Remove tag.
    $content =~ s(&lt;[a-z]+\b.*?&gt;)()gis;
    $content =~ s(&lt;/[a-z]+\b.*?&gt;)()gis;

    # Revert &.
    $content =~ s/&amp;/&/g;

    return $content;
}

1;

=head1 NAME

Yuki::RSSReader - A simple RSS reader class.

=head1 SYNOPSYS

    use Yuki::RSSReader;

    my $reader = new Yuki::RSSReader();
    my $n = $reader->run();
    print "Updated: $n sites.\n";

=head1 DESCRIPTION

Yuki::RSSReader is a simple RSS reader class.
It retrieves RSS files and converts into human-readable HTML
using HTML::Template.

=head1 METHODS

=over 4

=item $reader = new Yuki::KissReader(%options)

Constructs a new C<Yuki::KissReader) object.
Given options are passed to C<LWP::UserAgent> except:

    KEY                 DEFAULT
    ----------          ----------
    debug               0
    save_rss            0
    remove_status_file  0
    status_file         "_status"
    theme_dir           "./theme/default"
    forced_update       0
    agent               "KissReader/#.#.#"
    output_dir          "./html"
    expire_days         0 (no expire)
    proxy               ""
    timeout             180
    encoding            "UTF-8"

=item $reader->agent

=item $reader->agent($user_agent)

Set the user agent for this RSS reader.

=back

=head1 SEE ALSO

L<XML::RSS::Parser>

=head1 AUTHOR

Hiroshi Yuki <hyuki@hyuki.com> http://www.hyuki.com/kissreader/

=head1 LICENSE

Copyright (C) 2004 by Hiroshi Yuki.

This program is free software; you can redistribute it and/or
modify it under the same terms as Perl itself.

=cut
