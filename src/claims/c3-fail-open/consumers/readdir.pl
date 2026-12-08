opendir(my $d, $ARGV[0]) or die "opendir: $!";
my @e = sort grep { !/^\./ } readdir($d);
printf "readdir: [%s] \$!=(%s)\n", join(",", @e), ($! ? "$!" : "");
