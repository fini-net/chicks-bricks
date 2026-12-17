# project justfile

# Pass recipe arguments as positional shell parameters ($1, $2, ...)
# instead of {{...}} text substitution, so bash quoting — not just's
# templater — owns argument handling (injection-safe; see #347)
set positional-arguments := true

import? '.just/compliance.just'
import? '.just/gh-process.just'
import? '.just/pr-hook.just'
import? '.just/shellcheck.just'
import? '.just/cue-verify.just'
import? '.just/claude.just'
import? '.just/copilot.just'
import? '.just/repo-toml.just'
import? '.just/template-sync.just'
import? '.just/hooks.just'

# list recipes (default works without naming it)
[group('Utility')]
list:
    just --list
    @echo "{{GREEN}}Your justfile is waiting for more scripts and snippets{{NORMAL}}"

# run the perl test suite (live API tests skip without REBRICKABLE_API_KEY)
[group('Test')]
test:
    prove -lr t/

# run the perl test suite under Devel::Cover: text summary here, full
# annotated HTML report in cover_db/coverage.html.  CI's coverage job
# (.github/workflows/coverage.yml) uses this same invocation and uploads
# the clover XML to Codecov.  Needs `cpanm Devel::Cover
# Devel::Cover::Report::Clover` - the recipe detects its absence and
# exits with that hint (the same detect-and-explain pattern the tools
# use for IO::Socket::SSL).
# run the suite under Devel::Cover, report to cover_db/ (text + HTML)
[group('Test')]
cover:
    #!/usr/bin/env bash
    set -euo pipefail
    if ! perl -MDevel::Cover -e1 >/dev/null 2>&1; then
        echo "Devel::Cover is not installed. Coverage needs it plus the Clover reporter:" >&2
        echo "    cpanm Devel::Cover Devel::Cover::Report::Clover" >&2
        exit 1
    fi
    rm -rf cover_db
    PERL5OPT="-MDevel::Cover=+ignore,^t/,prove$" prove -lr t/
    cover -report=text
    cover -report=html
    echo "{{GREEN}}open cover_db/coverage.html for the annotated report{{NORMAL}}"

# build the CPAN tarball and prove it offline from a pristine extract;
# fail loudly if the committed MANIFEST has drifted (issue #12 step 4;
# ExtUtils::MakeMaker ships with perl).  The packaging step in
# .github/workflows/perl-test.yml mirrors this recipe; keep the two in
# sync deliberately - CI does not install just for this, for the same
# no-third-party-tooling reason this repo hand-rolls perlcritic
# (issue #12, step 1).
[group('Test')]
disttest:
    #!/usr/bin/env bash
    set -euo pipefail
    trap 'make realclean >/dev/null 2>&1 || true' EXIT
    perl Makefile.PL
    make manifest
    if ! git diff --exit-code HEAD -- MANIFEST; then
        echo "MANIFEST drifted from HEAD: review the diff above - either commit the regenerated MANIFEST, or remove the stray file that caused it" >&2
        exit 1
    fi
    rm -f Lego-Tools-*.tar.gz
    make dist
    make disttest

# Turn a Brickset collection export into a private gist listing which
# sets live in which storage box.  The box comes from each set's
# UserNotes ("in Sets 04", "In Big Sets 06." - case and trailing period
# don't matter).  Every run makes a new gist; the URL is printed at the end.
# make a private gist of which sets are in which storage box
[group('Collection')]
storage_boxes csv="":
    #!/usr/bin/env bash
    set -euo pipefail
    csv="${1:-$HOME/Downloads/Brickset-list.csv}"
    if [[ ! -r "$csv" ]]; then
        echo "{{RED}}can't read $csv - export your collection from Brickset first{{NORMAL}}" >&2
        exit 1
    fi
    tmpdir=$(mktemp -d)
    trap 'rm -rf "$tmpdir"' EXIT
    md="$tmpdir/lego-storage-boxes.md"
    just _storage_boxes_md "$csv" > "$md"
    echo "{{BLUE}}$(grep -c '^## ' "$md") sections written, creating private gist...{{NORMAL}}"
    gh gist create --desc "LEGO sets by storage box ($(date +%Y-%m-%d))" "$md"

# render the storage-box markdown for `storage_boxes` (stdout)
[private]
_storage_boxes_md csv:
    #!/usr/bin/env perl
    use strict;
    use warnings;
    use lib 'lib';
    use Lego::PartsList;

    my $csv = $ARGV[0];
    open my $fh, '<:encoding(UTF-8)', $csv or die "$csv: $!\n";
    binmode STDOUT, ':encoding(UTF-8)';

    # Brickset quotes every field and UserNotes can hold newlines, so
    # glue physical lines together until the quotes balance.
    my @records;
    my $buf = q{};
    while ( my $line = <$fh> ) {
        $line =~ s/\r?\n\z//;
        $buf = length $buf ? "$buf\n$line" : $line;
        next if ( $buf =~ tr/"// ) % 2;
        push @records, [ Lego::PartsList->parse_csv($buf) ];
        $buf = q{};
    }
    close $fh;
    die "$csv: unterminated quoted field at end of file\n" if length $buf;

    my @header = @{ shift @records };
    my %col;
    @col{@header} = 0 .. $#header;
    for my $need (qw(Number Variant SetName Theme YearFrom Pieces QtyOwned UserNotes)) {
        die "$csv: no $need column - is this a Brickset export?\n"
            unless exists $col{$need};
    }

    my ( %box, @loose );
    for my $r (@records) {
        my %s = map { $_ => $r->[ $col{$_} ] // q{} } keys %col;
        next unless $s{QtyOwned} =~ /\A[1-9]/;
        if ( $s{UserNotes} =~ /\bin\s+((?:big\s+)?sets)\s+(\d+)/i ) {
            my $kind = lc $1 eq 'sets' ? 'Sets' : 'Big Sets';
            push @{ $box{ sprintf '%s %02d', $kind, $2 } }, \%s;
        }
        else { push @loose, \%s }
    }

    # "Big Sets" boxes first, then "Sets", each in number order.
    my @boxes = sort {
        ( $a =~ /^Big/ ? 0 : 1 ) <=> ( $b =~ /^Big/ ? 0 : 1 ) || $a cmp $b
    } keys %box;

    my $cell = sub { ( my $t = shift ) =~ s/\|/\\|/g; $t =~ s/\A\s+|\s+\z//g; $t };
    my $boxed = 0;
    $boxed += @{ $box{$_} } for @boxes;
    printf "# LEGO sets by storage box\n\n%d sets in %d boxes; %d owned sets have no box noted.\n\n",
        $boxed, scalar @boxes, scalar @loose;
    print "Boxes: ", join( ', ', map { ( my $anchor = lc $_ ) =~ s/ /-/g; "[$_](#$anchor)" } @boxes ), "\n";

    for my $name (@boxes) {
        my @sets = sort { $a->{Theme} cmp $b->{Theme} || $a->{Number} cmp $b->{Number} } @{ $box{$name} };
        printf "\n## %s\n\n%d sets\n\n", $name, scalar @sets;
        print "| Set | Name | Theme | Year | Pieces | Qty |\n";
        print "| --- | --- | --- | ---: | ---: | ---: |\n";
        printf "| %s-%s | %s | %s | %s | %s | %s |\n",
            $_->{Number}, $_->{Variant}, $cell->( $_->{SetName} ), $cell->( $_->{Theme} ),
            $_->{YearFrom}, $_->{Pieces}, $_->{QtyOwned}
            for @sets;
    }

    if (@loose) {
        printf "\n## Not in a box\n\n<details><summary>%d sets</summary>\n\n", scalar @loose;
        print "| Set | Name | Theme | Year |\n| --- | --- | --- | ---: |\n";
        printf "| %s-%s | %s | %s | %s |\n",
            $_->{Number}, $_->{Variant}, $cell->( $_->{SetName} ), $cell->( $_->{Theme} ), $_->{YearFrom}
            for sort { $a->{Theme} cmp $b->{Theme} || $a->{Number} cmp $b->{Number} } @loose;
        print "\n</details>\n";
    }
