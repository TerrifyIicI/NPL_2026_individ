#!/usr/bin/env perl
use strict;
use warnings;
use IO::Socket::INET;
use Digest::SHA;
use Getopt::Long;

my $host = 'localhost';
my $port = 6000;
my $file = '';
my $out = '';

GetOptions(
    'host=s' => \$host,
    'port=i' => \$port,
    'file=s' => \$file,
    'out=s'  => \$out,
) or die "Usage: $0 --host HOST --port PORT --file FILENAME --out OUTPUT\n";

die "Missing required arguments\n" unless $file && $out;

# Check if file exists for resume
my $offset = 0;
if (-f $out) {
    $offset = -s $out;
    print "File exists, resuming from offset $offset\n";
}

# Connect to server
my $sock = IO::Socket::INET->new(
    PeerAddr => $host,
    PeerPort => $port,
    Proto    => 'tcp',
) or die "Cannot connect to $host:$port: $!\n";

print "Connected to $host:$port\n";

# Send request
my $request = "GET $file $offset";
if ($offset) {
    open(my $partial, '<:raw', $out) or die "Cannot read partial download: $!";
    $request .= ' ' . Digest::SHA->new(256)->addfile($partial)->hexdigest;
    close($partial);
}
$request .= "\n";
print "Sending: $request";
print $sock $request;

# Read response headers
my $size_line = <$sock>;
die "Server error: $1\n" if defined $size_line && $size_line =~ /^ERROR (.+)/;
my $hash_line = <$sock>;
my $data_line = <$sock>;

unless (defined $size_line && defined $hash_line && defined $data_line) {
    die "Incomplete response from server\n";
}

chomp($size_line);
chomp($hash_line);
chomp($data_line);

# Parse headers
unless ($size_line =~ /^SIZE (\d+)$/) {
    die "Invalid SIZE response: $size_line\n";
}
my $total_size = $1;

unless ($hash_line =~ /^SHA256 ([0-9a-f]{64})$/) {
    die "Invalid SHA256 response: $hash_line\n";
}
my $expected_hash = $1;

unless ($data_line eq 'DATA') {
    die "Expected DATA line, got: $data_line\n";
}

print "File size: $total_size bytes\n";
print "Expected SHA-256: $expected_hash\n";

# Keep the identity of an interrupted download until it is verified.
my $identity = "$out.resume-sha256";
if ($offset && -f $identity) {
    open(my $saved, '<', $identity) or die "Cannot read $identity: $!";
    chomp(my $previous = <$saved>);
    close($saved);
    die "Source changed since the interrupted download\n" if $previous ne $expected_hash;
}
open(my $saved, '>', $identity) or die "Cannot write $identity: $!";
print $saved "$expected_hash\n";
close($saved) or die "Cannot save download identity: $!";

# Open output file for writing (append if resuming)
my $mode = $offset > 0 ? '>>' : '>';
open(my $fh, $mode, $out) or die "Cannot open $out: $!\n";
binmode($fh);

# Receive data in chunks
my $buffer;
my $chunk_size = 8192;
my $received = 0;
my $total_received = $offset;

print "Receiving data...\n";

while (my $bytes_read = read($sock, $buffer, $chunk_size)) {
    print $fh $buffer;
    $received += $bytes_read;
    $total_received += $bytes_read;

    # Progress indicator
    if ($received % (1024 * 1024) == 0 || $total_received == $total_size) {
        printf("Received: %d / %d bytes (%.1f%%)\n",
            $total_received, $total_size,
            ($total_received / $total_size * 100));
    }
}

close($fh);
close($sock);

print "Download complete. Received $received bytes.\n";
print "Total file size: $total_received bytes\n";

# Verify file size
if ($total_received != $total_size) {
    die "Size mismatch: expected $total_size, got $total_received\n";
}

# Calculate SHA-256 of downloaded file
print "Calculating SHA-256...\n";
my $sha = Digest::SHA->new(256);
open(my $fh_verify, '<', $out) or die "Cannot open $out for verification: $!\n";
binmode($fh_verify);
$sha->addfile($fh_verify);
close($fh_verify);
my $actual_hash = $sha->hexdigest();

print "Calculated SHA-256: $actual_hash\n";

# Verify hash
if ($actual_hash eq $expected_hash) {
    unlink($identity) or die "Cannot remove $identity: $!";
    print "✓ SHA-256 verification passed!\n";
} else {
    die "✗ SHA-256 verification failed!\n  Expected: $expected_hash\n  Got:      $actual_hash\n";
}
