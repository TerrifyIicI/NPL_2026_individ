#!/usr/bin/env perl
use strict;
use warnings;
use IO::Socket::INET;
use Digest::SHA;
use Getopt::Long;
use File::Spec;
use Cwd qw(realpath);

my $port = 6000;
my $dir = '.';

GetOptions(
    'port=i' => \$port,
    'dir=s'  => \$dir,
) or die "Usage: $0 --port PORT --dir DIRECTORY\n";

die "Directory $dir does not exist\n" unless -d $dir;

$dir = realpath($dir);
my $server = IO::Socket::INET->new(
    LocalPort => $port,
    Listen    => 5,
    Reuse     => 1,
    Proto     => 'tcp',
) or die "Cannot create server: $!\n";

print "Server listening on port $port, serving files from $dir\n";

while (my $client = $server->accept()) {
    my $peer = $client->peerhost();
    print "Connection from $peer\n";

    eval {
        handle_client($client);
    };
    if ($@) {
        print "Error handling client: $@\n";
    }

    close($client);
}

sub handle_client {
    my ($client) = @_;

    # Read request line
    my $request = <$client>;
    unless (defined $request) {
        die "No request received\n";
    }

    chomp($request);
    print "Request: $request\n";

    # Parse: GET filename offset
    unless ($request =~ /^GET\s+(\S+)\s+(\d+)(?: ([0-9a-f]{64}))?$/) {
        print $client "ERROR Invalid request format\n";
        die "Invalid request: $request\n";
    }

    my ($filename, $offset, $prefix_hash) = ($1, $2, $3);

    # Security: prevent directory traversal
    if ($filename =~ /\.\./ || $filename =~ /^\//) {
        print $client "ERROR Invalid filename\n";
        die "Invalid filename: $filename\n";
    }

    my $filepath = realpath(File::Spec->catfile($dir, $filename));

    unless (defined $filepath && File::Spec->abs2rel($filepath, $dir) !~ m{^(?:\.\.(?:/|$)|/)} && -f $filepath) {
        print $client "ERROR File not found\n";
        die "File not found: $filepath\n";
    }

    open(my $fh, '<:raw', $filepath) or die "Cannot read $filepath: $!";
    my $filesize = -s $fh;

    if ($offset > $filesize) {
        print $client "ERROR Offset exceeds file size\n";
        die "Offset $offset exceeds file size $filesize\n";
    }

    # Calculate SHA-256 of entire file
    my $sha = Digest::SHA->new(256);
    if (defined $prefix_hash) {
        my $remaining = $offset;
        while ($remaining > 0) {
            my $count = read($fh, my $chunk, $remaining > 8192 ? 8192 : $remaining);
            die "Cannot read prefix" unless $count;
            $sha->add($chunk);
            $remaining -= $count;
        }
        if ($sha->clone->hexdigest ne $prefix_hash) {
            print $client "ERROR Source prefix changed\n";
            return;
        }
    }
    $sha->addfile($fh);
    my $hash = $sha->hexdigest;
    seek($fh, $offset, 0) or die "Cannot seek to offset $offset: $!";

    # Send response headers
    print $client "SIZE $filesize\n";
    print $client "SHA256 $hash\n";
    print $client "DATA\n";

    # Stream file in chunks
    my $buffer;
    my $chunk_size = 8192;
    my $sent = 0;

    while (my $bytes_read = read($fh, $buffer, $chunk_size)) {
        print $client $buffer;
        $sent += $bytes_read;
    }

    close($fh);

    print "Sent $sent bytes from offset $offset (total file size: $filesize)\n";
}
