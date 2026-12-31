use strict;
use warnings;
use Test::More;
plan skip_all => 'DB_File is optional' unless eval { require DB_File; 1 };

use CHI::t::Driver::DB_File;
CHI::t::Driver::DB_File->runtests;
