#!/usr/bin/env perl

# This file is part of Koha.
#
# Koha is free software; you can redistribute it and/or modify it
# under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 3 of the License, or
# (at your option) any later version.
#
# Koha is distributed in the hope that it will be useful, but
# WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Koha; if not, see <https://www.gnu.org/licenses>.

use Modern::Perl;

use Test::NoWarnings;
use Test::More tests => 126;
use Test::MockModule;
use Test::Mojo;
use t::lib::Mocks;
use t::lib::TestBuilder;
use t::lib::Dates;

use DateTime;

use C4::Context;
use C4::Circulation qw( AddIssue AddReturn CanBookBeIssued );
use C4::Reserves    qw( AddReserve ModReserveAffect );

use Koha::ActionLogs;
use Koha::CirculationRules;
use Koha::Database;
use Koha::Holds;
use Koha::Library::Groups;
use Koha::Booking;
use Koha::Recall;
use Koha::DateUtils qw( dt_from_string output_pref );

use JSON qw( encode_json from_json );

my $schema  = Koha::Database->schema;
my $builder = t::lib::TestBuilder->new;

t::lib::Mocks::mock_preference( 'RESTBasicAuth', 1 );
my $t = Test::Mojo->new('Koha::REST::V1');

$schema->storage->txn_begin;

my $dbh = C4::Context->dbh;

my $librarian = $builder->build_object(
    {
        class => 'Koha::Patrons',
        value => { flags => 2 }
    }
);
my $password = 'thePassword123';
$librarian->set_password( { password => $password, skip_validation => 1 } );
my $userid = $librarian->userid;

my $patron = $builder->build_object(
    {
        class => 'Koha::Patrons',
        value => { flags => 0 }
    }
);
my $unauth_password = 'thePassword000';
$patron->set_password( { password => $unauth_password, skip_validattion => 1 } );
my $unauth_userid = $patron->userid;
my $patron_id     = $patron->borrowernumber;

my $branchcode = $builder->build( { source => 'Branch' } )->{branchcode};

$t->get_ok("//$userid:$password@/api/v1/checkouts?patron_id=$patron_id")->status_is(200)->json_is( [] );

my $notexisting_patron_id = $patron_id + 1;
$t->get_ok("//$userid:$password@/api/v1/checkouts?patron_id=$notexisting_patron_id")->status_is(200)->json_is( [] );

my $bookings_librarian = $builder->build_object(
    {
        class => 'Koha::Patrons',
        value => { flags => 0 }     # no additional permissions
    }
);
$builder->build(
    {
        source => 'UserPermission',
        value  => {
            borrowernumber => $bookings_librarian->borrowernumber,
            module_bit     => 1,
            code           => 'manage_bookings',
        },
    }
);
$bookings_librarian->set_password( { password => $password, skip_validation => 1 } );
my $bookings_userid = $bookings_librarian->userid;

$t->get_ok("//$bookings_userid:$password@/api/v1/checkouts?patron_id=$patron_id")
    ->status_is( 200, 'manage_bookings allows checkouts access' )
    ->json_is( [] );

Koha::CirculationRules->set_rules(
    {
        categorycode => undef,
        itemtype     => undef,
        branchcode   => undef,
        rules        => {
            renewalperiod   => 7,
            renewalsallowed => 1,
            issuelength     => 5,
        }
    }
);

my $item1 = $builder->build_sample_item;
my $item2 = $builder->build_sample_item;
my $item3 = $builder->build_sample_item;
my $item4 = $builder->build_sample_item;

my $date_due  = DateTime->now->add( weeks => 2 );
my $issue1    = C4::Circulation::AddIssue( $patron, $item1->barcode, $date_due );
my $date_due1 = Koha::DateUtils::dt_from_string( $issue1->date_due );
my $issue2    = C4::Circulation::AddIssue( $patron, $item2->barcode, $date_due );
my $date_due2 = Koha::DateUtils::dt_from_string( $issue2->date_due );
my $issue3    = C4::Circulation::AddIssue( $librarian, $item3->barcode, $date_due );
my $date_due3 = Koha::DateUtils::dt_from_string( $issue3->date_due );
my $issue4    = C4::Circulation::AddIssue( $patron, $item4->barcode );
C4::Circulation::AddReturn( $item4->barcode, $branchcode );

$t->get_ok("//$userid:$password@/api/v1/checkouts?patron_id=$patron_id")
    ->status_is(200)
    ->json_is( '/0/patron_id' => $patron_id )
    ->json_is( '/0/item_id'   => $item1->itemnumber )
    ->json_is( '/0/due_date'  => output_pref( { dateformat => "rfc3339", dt => $date_due1 } ) )
    ->json_is( '/1/patron_id' => $patron_id )
    ->json_is( '/1/item_id'   => $item2->itemnumber )
    ->json_is( '/1/due_date'  => output_pref( { dateformat => "rfc3339", dt => $date_due2 } ) )
    ->json_hasnt('/2');

# Test checked_in parameter, zero means, the response is same as without it
$t->get_ok("//$userid:$password@/api/v1/checkouts?patron_id=$patron_id&checked_in=0")
    ->status_is(200)
    ->json_is( '/0/patron_id' => $patron_id )
    ->json_is( '/0/item_id'   => $item1->itemnumber )
    ->json_is( '/0/due_date'  => output_pref( { dateformat => "rfc3339", dt => $date_due1 } ) )
    ->json_is( '/1/patron_id' => $patron_id )
    ->json_is( '/1/item_id'   => $item2->itemnumber )
    ->json_is( '/1/due_date'  => output_pref( { dateformat => "rfc3339", dt => $date_due2 } ) )
    ->json_hasnt('/2');

# Test checked_in parameter, one measn, the checked in checkout is in the response too
$t->get_ok("//$userid:$password@/api/v1/checkouts?patron_id=$patron_id&checked_in=1")
    ->status_is(200)
    ->json_is( '/0/patron_id' => $patron_id )
    ->json_is( '/0/item_id'   => $item4->itemnumber )
    ->json_hasnt('/1');

$item4->delete;
$t->get_ok("//$userid:$password@/api/v1/checkouts?patron_id=$patron_id&checked_in=1")
    ->status_is(200)
    ->json_is( '/0/patron_id' => $patron_id )
    ->json_is( '/0/item_id'   => undef );

$t->get_ok( "//$unauth_userid:$unauth_password@/api/v1/checkouts/" . $issue3->issue_id )->status_is(403)->json_is(
    {
        error                => "Authorization failure. Missing required permission(s).",
        required_permissions => { circulate => "circulate_remaining_permissions" }
    }
);

$t->get_ok("//$userid:$password@/api/v1/checkouts?patron_id=$patron_id")
    ->status_is(200)
    ->json_is( '/0/patron_id' => $patron_id )
    ->json_is( '/0/item_id'   => $item1->itemnumber )
    ->json_is( '/0/due_date'  => output_pref( { dateformat => "rfc3339", dt => $date_due1 } ) )
    ->json_is( '/1/patron_id' => $patron_id )
    ->json_is( '/1/item_id'   => $item2->itemnumber )
    ->json_is( '/1/due_date'  => output_pref( { dateformat => "rfc3339", dt => $date_due2 } ) )
    ->json_hasnt('/2');

$t->get_ok("//$userid:$password@/api/v1/checkouts?patron_id=$patron_id&_per_page=1&_page=1")
    ->status_is(200)
    ->header_is( 'X-Total-Count', '2' )
    ->header_like( 'Link', qr|rel="next"| )
    ->header_like( 'Link', qr|rel="first"| )
    ->header_like( 'Link', qr|rel="last"| )
    ->json_is( '/0/patron_id' => $patron_id )
    ->json_is( '/0/item_id'   => $item1->itemnumber )
    ->json_is( '/0/due_date'  => output_pref( { dateformat => "rfc3339", dt => $date_due1 } ) )
    ->json_hasnt('/1');

$t->get_ok("//$userid:$password@/api/v1/checkouts?patron_id=$patron_id&_per_page=1&_page=2")
    ->status_is(200)
    ->header_is( 'X-Total-Count', '2' )
    ->header_like( 'Link', qr|rel="prev"| )
    ->header_like( 'Link', qr|rel="first"| )
    ->header_like( 'Link', qr|rel="last"| )
    ->json_is( '/0/patron_id' => $patron_id )
    ->json_is( '/0/item_id'   => $item2->itemnumber )
    ->json_is( '/0/due_date'  => output_pref( { dateformat => "rfc3339", dt => $date_due2 } ) )
    ->json_hasnt('/1');

$t->get_ok( "//$userid:$password@/api/v1/checkouts/" . $issue1->issue_id )
    ->status_is(200)
    ->json_is( '/patron_id' => $patron_id )
    ->json_is( '/item_id'   => $item1->itemnumber )
    ->json_is( '/due_date'  => output_pref( { dateformat => "rfc3339", dt => $date_due1 } ) )
    ->json_hasnt('/1');

$t->get_ok( "//$userid:$password@/api/v1/checkouts/" . $issue1->issue_id )
    ->status_is(200)
    ->json_is( '/due_date' => output_pref( { dateformat => "rfc3339", dt => $date_due1 } ) );

$t->get_ok( "//$userid:$password@/api/v1/checkouts/" . $issue2->issue_id )
    ->status_is(200)
    ->json_is( '/due_date' => output_pref( { dateformat => "rfc3339", dt => $date_due2 } ) );

my $expected_datedue =
    $date_due->set_time_zone('local')->add( days => 7 )->set( hour => 23, minute => 59, second => 0 );

$t->post_ok( "//$userid:$password@/api/v1/checkouts/" . $issue1->issue_id . "/renewal" )
    ->status_is(201)
    ->json_is( '/due_date' => output_pref( { dateformat => "rfc3339", dt => $expected_datedue } ) )
    ->header_is( Location => "/api/v1/checkouts/" . $issue1->issue_id . "/renewal" );

my $renewal = $issue1->renewals->last;
is( $renewal->renewal_type, 'Manual', 'Manual renewal recorded' );

$t->get_ok( "//$userid:$password@/api/v1/checkouts/" . $issue1->issue_id . "/renewals" )
    ->status_is(200)
    ->json_is( '/0/checkout_id' => $issue1->issue_id )
    ->json_is( '/0/interface'   => 'api' )
    ->json_is( '/0/renewer_id'  => $librarian->borrowernumber );

$t->post_ok( "//$unauth_userid:$unauth_password@/api/v1/checkouts/" . $issue3->issue_id . "/renewal" )
    ->status_is(403)
    ->json_is(
    {
        error                => "Authorization failure. Missing required permission(s).",
        required_permissions => { circulate => "circulate_remaining_permissions" }
    }
    );

$t->get_ok( "//$userid:$password@/api/v1/checkouts/" . $issue2->issue_id . "/allows_renewal" )
    ->status_is(200)
    ->json_is(
    {
        allows_renewal   => Mojo::JSON->true,
        max_renewals     => 1,
        unseen_renewals  => 0,
        current_renewals => 0,
        error            => undef
    }
    );

$t->post_ok( "//$userid:$password@/api/v1/checkouts/" . $issue2->issue_id . "/renewal" )
    ->status_is(201)
    ->json_is( '/due_date' => output_pref( { dateformat => "rfc3339", dt => $expected_datedue } ) )
    ->header_is( Location => "/api/v1/checkouts/" . $issue2->issue_id . "/renewal" );

$t->post_ok( "//$userid:$password@/api/v1/checkouts/" . $issue1->issue_id . "/renewal" )
    ->status_is(403)
    ->json_is( { error => 'Renewal not authorized (too_many)', error_code => 'too_many' } );

$t->get_ok( "//$userid:$password@/api/v1/checkouts/" . $issue2->issue_id . "/allows_renewal" )
    ->status_is(200)
    ->json_is(
    {
        allows_renewal   => Mojo::JSON->false,
        max_renewals     => 1,
        unseen_renewals  => 0,
        current_renewals => 1,
        error            => 'too_many'
    }
    );

#Confirm we can get a checkout with a note
$issue1->note("Test")->notedate( dt_from_string() )->store;
$t->get_ok("//$userid:$password@/api/v1/checkouts")->status_is(200);

$schema->storage->txn_rollback;

subtest 'get_availability() tests' => sub {

    plan tests => 61;

    $schema->storage->txn_begin;

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $other   = $builder->build_object( { class => 'Koha::Libraries' } );

    # flags => 2: all circulate permissions, force_checkout included
    my $librarian =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 2, branchcode => $library->id } } );

    # These tests are not about patron visibility
    see_all_patrons($librarian);
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $userid = $librarian->userid;

    my $unprivileged = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 0 } } );
    $unprivileged->set_password( { password => $password, skip_validation => 1 } );
    my $unprivileged_userid = $unprivileged->userid;

    my $patron    = build_patron();
    my $patron_id = $patron->id;
    my $item      = $builder->build_sample_item;
    my $item_id   = $item->id;

    my ( %impossible, %confirmation, %alerts, %messages, $userenv_library );
    my $mocked_circ = Test::MockModule->new('C4::Circulation');
    $mocked_circ->mock(
        'CanBookBeIssued',
        sub {
            $userenv_library = C4::Context->userenv->{branch};
            return ( {%impossible}, {%confirmation}, {%alerts}, {%messages} );
        }
    );

    my $url = "//$userid:$password@/api/v1/checkouts/availability?item_id=$item_id&patron_id=$patron_id";

    $t->get_ok("//$unprivileged_userid:$password@/api/v1/checkouts/availability?item_id=$item_id&patron_id=$patron_id")
        ->status_is(403);

    # Not found
    my $deleted_item    = $builder->build_sample_item;
    my $deleted_item_id = $deleted_item->id;
    $deleted_item->delete;
    $t->get_ok("//$userid:$password@/api/v1/checkouts/availability?item_id=$deleted_item_id&patron_id=$patron_id")
        ->status_is(404)
        ->json_is( '/error_code' => 'not_found' );

    my $deleted_patron    = build_patron();
    my $deleted_patron_id = $deleted_patron->id;
    $deleted_patron->delete;
    $t->get_ok("//$userid:$password@/api/v1/checkouts/availability?item_id=$item_id&patron_id=$deleted_patron_id")
        ->status_is(404)
        ->json_is( '/error_code' => 'not_found' );

    # Available
    $t->get_ok($url)->status_is(200)->json_is(
        {
            blockers           => {},
            confirms           => {},
            warnings           => {},
            forced             => [],
            confirmation_token => undef,
        }
    );

    # Blocked
    %impossible = ( GNA => 1 );
    $t->get_ok($url)
        ->status_is(200)
        ->json_is( '/blockers'           => { gone_no_address => 1 } )
        ->json_is( '/confirms'           => {} )
        ->json_is( '/confirmation_token' => undef );
    %impossible = ();

    # Warnings
    %alerts   = ( OTHER_CHARGES                    => '5.00' );
    %messages = ( ONSITE_CHECKOUT_WILL_BE_SWITCHED => 1 );
    $t->get_ok($url)
        ->status_is(200)
        ->json_is( '/blockers' => {} )
        ->json_is( '/warnings' => { other_charges => '5.00', onsite_checkout_will_be_switched => 1 } );
    %alerts   = ();
    %messages = ();

    # Needs confirmation
    %confirmation = ( DEBT => '10.00' );
    $t->get_ok($url)->status_is(200)->json_is( '/confirms' => { debt => '10.00' } )->json_has('/confirmation_token');
    my $availability = $item->checkout_availability( { patron => $patron, user => $librarian } );
    ok(
        $availability->check_token( $t->tx->res->json('/confirmation_token') ),
        'Token bound to item, patron and user'
    );
    %confirmation = ();

    # Overrides
    %impossible = ( GNA => 1, DEBARRED => 1 );
    $t->get_ok( $url => { 'x-koha-override' => 'gone_no_address' } )
        ->status_is(200)
        ->json_is( '/blockers' => { patron_debarred => 1 } )
        ->json_is( '/warnings' => { gone_no_address => 1 } )
        ->json_is( '/forced'   => ['gone_no_address'] );

    $t->get_ok( $url => { 'x-koha-override' => 'any' } )
        ->status_is(200)
        ->json_is( '/blockers' => {} )
        ->json_is( '/warnings' => { gone_no_address => 1, patron_debarred => 1 } )
        ->json_is( '/forced'   => [ 'gone_no_address', 'patron_debarred' ] );
    %impossible = ();

    # Unforceable blocker
    %impossible = ( NO_OPEN_DAYS => 1 );
    $t->get_ok( $url => { 'x-koha-override' => 'any' } )
        ->status_is(200)
        ->json_is( '/blockers' => { no_open_days => 1 } )
        ->json_is( '/forced'   => [] );
    %impossible = ();

    # Overrides require force_checkout
    my $circulator        = build_circulator();
    my $circulator_userid = $circulator->userid;
    %impossible = ( GNA => 1 );
    $t->get_ok(
        "//$circulator_userid:$password@/api/v1/checkouts/availability?item_id=$item_id&patron_id=$patron_id" =>
            { 'x-koha-override' => 'any' } )
        ->status_is(200)
        ->json_is( '/blockers' => { gone_no_address => 1 } )
        ->json_is( '/forced'   => [] );
    %impossible = ();

    # Library
    $t->get_ok($url)->status_is(200);
    is( $userenv_library, $library->id, 'The logged in library is used by default' );

    $t->get_ok( $url . '&library_id=' . $other->id )->status_is(200);
    is( $userenv_library, $other->id, 'The library_id parameter is used' );

    my $deleted_library    = $builder->build_object( { class => 'Koha::Libraries' } );
    my $deleted_library_id = $deleted_library->id;
    $deleted_library->delete;
    $t->get_ok( $url . "&library_id=$deleted_library_id" )
        ->status_is(400)
        ->json_is( '/error_code' => 'invalid_parameter_value' );

    t::lib::Mocks::mock_preference( 'IndependentBranches', 1 );

    # With IndependentBranches, patrons from other libraries are not found
    my $patron_library_id = $patron->branchcode;
    $patron->set( { branchcode => $other->id } )->store;
    $t->get_ok($url)->status_is( 404, 'IndependentBranches: patrons from other libraries are not found' );
    $patron->set( { branchcode => $library->id } )->store;

    $t->get_ok( $url . '&library_id=' . $other->id )->status_is(403)->json_is( '/error_code' => 'library_not_allowed' );
    $t->get_ok( $url . '&library_id=' . $library->id )->status_is(200);

    my $superlibrarian =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 1, branchcode => $library->id } } );
    $superlibrarian->set_password( { password => $password, skip_validation => 1 } );
    my $superlibrarian_userid = $superlibrarian->userid;
    $t->get_ok(
              "//$superlibrarian_userid:$password@/api/v1/checkouts/availability?item_id=$item_id&patron_id=$patron_id"
            . '&library_id='
            . $other->id )->status_is( 200, 'Superlibrarians can use any library' );
    t::lib::Mocks::mock_preference( 'IndependentBranches', 0 );
    $patron->set( { branchcode => $patron_library_id } )->store;

    $schema->storage->txn_rollback;
};

subtest 'add() tests' => sub {

    plan tests => 80;

    $schema->storage->txn_begin;

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $other   = $builder->build_object( { class => 'Koha::Libraries' } );

    # flags => 2: all circulate permissions, force_checkout included
    my $librarian =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 2, branchcode => $library->id } } );

    # These tests are not about patron visibility
    see_all_patrons($librarian);
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $userid = $librarian->userid;

    my $unprivileged = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 0 } } );
    $unprivileged->set_password( { password => $password, skip_validation => 1 } );
    my $unprivileged_userid = $unprivileged->userid;

    my $patron    = build_patron();
    my $patron_id = $patron->id;

    my ( %impossible, %confirmation );
    my $mocked_circ = Test::MockModule->new('C4::Circulation');
    $mocked_circ->mock(
        'CanBookBeIssued',
        sub { return ( {%impossible}, {%confirmation}, {}, {} ); }
    );

    my $add_issue_params;
    my $mocked_controller = Test::MockModule->new('Koha::REST::V1::Checkouts');
    $mocked_controller->mock(
        'AddIssue',
        sub {
            $add_issue_params = $_[6];
            return C4::Circulation::AddIssue(@_);
        }
    );

    my $url = "//$userid:$password@/api/v1/checkouts";

    my $item = $builder->build_sample_item;
    $t->post_ok( "//$unprivileged_userid:$password@/api/v1/checkouts" => json =>
            { item_id => $item->id, patron_id => $patron_id } )->status_is(403);

    # Bad requests
    $t->post_ok( $url => json => { patron_id => $patron_id } )
        ->status_is(400)
        ->json_is( '/error_code' => 'item_id_or_external_id_required' );

    my $other_item = $builder->build_sample_item;
    $t->post_ok(
        $url => json => { item_id => $item->id, external_id => $other_item->barcode, patron_id => $patron_id } )
        ->status_is(409)
        ->json_is( '/error_code' => 'item_id_not_matching_external_id' );

    # Not found
    my $deleted_item    = $builder->build_sample_item;
    my $deleted_item_id = $deleted_item->id;
    $deleted_item->delete;
    $t->post_ok( $url => json => { item_id => $deleted_item_id, patron_id => $patron_id } )
        ->status_is(404)
        ->json_is( '/error_code' => 'not_found' );

    my $deleted_patron    = build_patron();
    my $deleted_patron_id = $deleted_patron->id;
    $deleted_patron->delete;
    $t->post_ok( $url => json => { item_id => $item->id, patron_id => $deleted_patron_id } )
        ->status_is(404)
        ->json_is( '/error_code' => 'not_found' );

    # Checkout
    $t->post_ok( $url => json => { item_id => $item->id, patron_id => $patron_id } )
        ->status_is(201)
        ->json_is( '/item_id'    => $item->id )
        ->json_is( '/patron_id'  => $patron_id )
        ->json_is( '/library_id' => $library->id, 'Checked out at the logged in library' );
    my $checkout_id = $t->tx->res->json('/checkout_id');
    $t->header_is( 'Location' => "/api/v1/checkouts/$checkout_id" );

    $item = $builder->build_sample_item;
    $t->post_ok( $url => json => { external_id => $item->barcode, patron_id => $patron_id } )
        ->status_is(201)
        ->json_is( '/item_id' => $item->id );

    # Embeds
    $item = $builder->build_sample_item;
    $t->post_ok(
        $url => { 'x-koha-embed' => 'item,item.biblio' } => json => { item_id => $item->id, patron_id => $patron_id } )
        ->status_is(201)
        ->json_is( '/item/external_id'  => $item->barcode )
        ->json_is( '/item/biblio/title' => $item->biblio->title );

    # Library
    $item = $builder->build_sample_item;
    $t->post_ok( $url => json => { item_id => $item->id, patron_id => $patron_id, library_id => $other->id } )
        ->status_is(201)
        ->json_is( '/library_id' => $other->id, 'Checked out at the library_id library' );

    $item = $builder->build_sample_item;
    t::lib::Mocks::mock_preference( 'IndependentBranches', 1 );
    $t->post_ok( $url => json => { item_id => $item->id, patron_id => $patron_id, library_id => $other->id } )
        ->status_is(403)
        ->json_is( '/error_code' => 'library_not_allowed' );
    t::lib::Mocks::mock_preference( 'IndependentBranches', 0 );
    is( $item->checkout, undef, 'Item not checked out' );

    # Blocked
    $item       = $builder->build_sample_item;
    %impossible = ( GNA => 1 );
    $t->post_ok( $url => json => { item_id => $item->id, patron_id => $patron_id } )
        ->status_is(403)
        ->json_is( '/error_code' => 'checkout_blocked' )
        ->json_is( '/blockers'   => { gone_no_address => 1 } );
    is( $item->checkout, undef, 'Item not checked out' );
    %impossible = ();

    # Confirmation
    %confirmation = ( DEBT => '10.00' );
    $t->post_ok( $url => json => { item_id => $item->id, patron_id => $patron_id } )
        ->status_is(412)
        ->json_is( '/error_code' => 'confirmation_required' )
        ->json_is( '/confirms'   => { debt => '10.00' } )
        ->json_is( '/forced'     => [] )
        ->json_has('/confirmation_token');
    my $token = $t->tx->res->json('/confirmation_token');
    is( $item->checkout, undef, 'Item not checked out' );

    $t->post_ok( "$url?confirmation=wrong" => json => { item_id => $item->id, patron_id => $patron_id } )
        ->status_is(412)
        ->json_is( '/error_code' => 'confirmation_required' );

    # The token is bound to the patron
    my $patron_b = build_patron();
    $t->post_ok( "$url?confirmation=$token" => json => { item_id => $item->id, patron_id => $patron_b->id } )
        ->status_is(412)
        ->json_is( '/error_code' => 'confirmation_required' );
    is( $item->checkout, undef, 'A token for a patron cannot be used for another one' );

    $t->post_ok( "$url?confirmation=$token" => json => { item_id => $item->id, patron_id => $patron_id } )
        ->status_is(201)
        ->json_is( '/patron_id' => $patron_id );
    $t->header_is( 'Location' => '/api/v1/checkouts/' . $t->tx->res->json('/checkout_id') );
    is_deeply( $add_issue_params->{confirmations}, ['DEBT'], 'Confirmations passed to AddIssue' );
    %confirmation = ();

    # Overrides
    $item       = $builder->build_sample_item;
    %impossible = ( GNA => 1 );
    $t->post_ok(
        $url => { 'x-koha-override' => 'gone_no_address' } => json => { item_id => $item->id, patron_id => $patron_id }
    )->status_is(201);
    is_deeply( $add_issue_params->{forced}, ['GNA'], 'Overridden blocker passed to AddIssue as forced' );

    # Overridden blockers along with confirmations
    $item         = $builder->build_sample_item;
    %confirmation = ( DEBT => '10.00' );
    $t->post_ok( $url => { 'x-koha-override' => 'any' } => json => { item_id => $item->id, patron_id => $patron_id } )
        ->status_is(412)
        ->json_is( '/confirms' => { debt => '10.00' } )
        ->json_is( '/forced'   => ['gone_no_address'] );
    $token = $t->tx->res->json('/confirmation_token');
    $t->post_ok( "$url?confirmation=$token" => { 'x-koha-override' => 'any' } => json =>
            { item_id => $item->id, patron_id => $patron_id } )->status_is(201);
    is_deeply( $add_issue_params->{forced},        ['GNA'],  'Overridden blocker passed to AddIssue as forced' );
    is_deeply( $add_issue_params->{confirmations}, ['DEBT'], 'Confirmations passed to AddIssue' );
    %confirmation = ();

    # Overrides require force_checkout
    my $circulator        = build_circulator();
    my $circulator_userid = $circulator->userid;
    $item = $builder->build_sample_item;
    $t->post_ok( "//$circulator_userid:$password@/api/v1/checkouts" => { 'x-koha-override' => 'any' } => json =>
            { item_id => $item->id, patron_id => $patron_id } )
        ->status_is(403)
        ->json_is( '/error_code' => 'checkout_blocked' )
        ->json_is( '/blockers'   => { gone_no_address => 1 } );
    %impossible = ();

    # Unforceable blocker
    %impossible = ( NO_OPEN_DAYS => 1 );
    $t->post_ok( $url => { 'x-koha-override' => 'any' } => json => { item_id => $item->id, patron_id => $patron_id } )
        ->status_is(403)
        ->json_is( '/blockers' => { no_open_days => 1 } );
    is( $item->checkout, undef, 'Item not checked out' );
    %impossible = ();

    # AddIssue failing without an exception
    {
        my $checkouts_mock = Test::MockModule->new('Koha::REST::V1::Checkouts');
        $checkouts_mock->mock( 'AddIssue', sub { return; } );
        $item = $builder->build_sample_item;
        $t->post_ok( $url => json => { item_id => $item->id, patron_id => $patron_id } )
            ->status_is(500)
            ->json_is( '/error_code' => 'internal_server_error' );
    }

    $schema->storage->txn_rollback;
};

subtest 'add() hold and recall handling tests' => sub {

    plan tests => 34;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AllowHoldCheckoutOverride', 1 );
    t::lib::Mocks::mock_preference( 'UseRecalls',                'opac' );

    Koha::CirculationRules->set_rules(
        {
            branchcode   => undef,
            categorycode => undef,
            itemtype     => undef,
            rules        => {
                maxissueqty      => 10,
                issuelength      => 7,
                reservesallowed  => 10,
                holds_per_record => 10,
                recalls_allowed  => 10,
            },
        }
    );

    my $library = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );

    # flags => 2: all circulate permissions
    my $librarian =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 2, branchcode => $library->id } } );
    see_all_patrons($librarian);
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $url = "//" . $librarian->userid . ":$password@/api/v1/checkouts";

    my $patron = build_patron();
    my $other  = build_patron();

    my $new_item = sub { return $builder->build_sample_item( { library => $library->id } ) };

    # A title level hold of the other patron, optionally waiting for the item
    my $hold_on = sub {
        my ( $item, $waiting ) = @_;
        my $hold_id = AddReserve(
            { branchcode => $library->id, borrowernumber => $other->id, biblionumber => $item->biblionumber } );
        ModReserveAffect( $item->itemnumber, $other->id, undef, $hold_id ) if $waiting;
        return Koha::Holds->find($hold_id);
    };

    # An item level recall of the other patron, optionally waiting
    my $recall_on = sub {
        my ( $item, $waiting ) = @_;
        my $recall = Koha::Recall->new(
            {
                patron_id         => $other->id,
                biblio_id         => $item->biblionumber,
                item_id           => $item->id,
                item_level        => 1,
                pickup_library_id => $library->id,
            }
        )->store;
        $recall->set_waiting if $waiting;
        return $recall->get_from_storage;
    };

    # Checks the item out, confirming if needed. The choices are passed as
    # query parameters. Returns the last response as [ status, error_code ]
    my $checkout = sub {
        my ( $item, $choices ) = @_;
        my $body  = { item_id => $item->id, patron_id => $patron->id };
        my @query = map { "$_=" . $choices->{$_} } sort keys %{ $choices // {} };
        my $res   = $t->ua->post( join( '?', $url, join( '&', @query ) || () ) => json => $body )->result;
        if ( $res->code == 412 ) {
            my $token = $res->json->{confirmation_token};
            $res = $t->ua->post( "$url?" . join( '&', @query, "confirmation=$token" ) => json => $body )->result;
        }
        return [ $res->code, $res->json->{error_code} ];
    };

    my $checked_out = sub { my ($item) = @_; return $item->get_from_storage->checkout ? 1 : 0 };

    # Pending hold of another patron
    my $item = $new_item->();
    my $hold = $hold_on->($item);
    is_deeply( $checkout->($item), [ 201, undef ], 'Pending hold, no choice: checked out' );
    ok( $hold->get_from_storage && !$hold->get_from_storage->found, 'The pending hold is kept' );

    $item = $new_item->();
    $hold = $hold_on->($item);
    is_deeply(
        $checkout->( $item, { hold_action => 'cancel' } ), [ 201, undef ],
        'Pending hold, cancel: checked out'
    );
    is( Koha::Holds->find( $hold->id ), undef, 'The pending hold is cancelled' );

    $item = $new_item->();
    $hold_on->($item);
    is_deeply(
        $checkout->( $item, { hold_action => 'revert' } ), [ 400, 'revert_hold_requires_waiting_hold' ],
        'Pending hold, revert: rejected'
    );
    is( $checked_out->($item), 0, 'Not checked out' );

    # Waiting hold of another patron
    $item = $new_item->();
    $hold_on->( $item, 'waiting' );
    is_deeply( $checkout->($item), [ 400, 'hold_handling_required' ], 'Waiting hold, no choice: rejected' );
    is( $checked_out->($item), 0, 'Not checked out' );

    is_deeply(
        $checkout->( $item, { hold_action => 'keep' } ), [ 400, undef ],
        'Waiting hold, invalid hold_action: rejected by the spec'
    );

    # Holds in transit or in processing are handled as waiting holds
    $item = $new_item->();
    $hold = $hold_on->($item);
    $hold->set( { itemnumber => $item->id } )->store->set_transfer;
    is_deeply( $checkout->($item), [ 400, 'hold_handling_required' ], 'Hold in transit, no choice: rejected' );

    $item = $new_item->();
    $hold = $hold_on->($item);
    $hold->set( { itemnumber => $item->id } )->store->set_processing;
    is_deeply(
        $checkout->( $item, { hold_action => 'revert' } ), [ 201, undef ],
        'Hold in processing, revert: checked out'
    );
    ok( $hold->get_from_storage && !$hold->get_from_storage->found, 'The hold in processing is back in the queue' );

    $item = $new_item->();
    $hold = $hold_on->( $item, 'waiting' );
    is_deeply(
        $checkout->( $item, { hold_action => 'revert' } ), [ 201, undef ],
        'Waiting hold, revert: checked out'
    );
    ok( $hold->get_from_storage && !$hold->get_from_storage->found, 'The waiting hold is back in the queue' );

    $item = $new_item->();
    $hold = $hold_on->( $item, 'waiting' );
    is_deeply(
        $checkout->( $item, { hold_action => 'cancel' } ), [ 201, undef ],
        'Waiting hold, cancel: checked out'
    );
    is( Koha::Holds->find( $hold->id ), undef, 'The waiting hold is cancelled' );

    # No hold
    is_deeply(
        $checkout->( $new_item->(), { hold_action => 'cancel' } ), [ 400, 'hold_handling_not_applicable' ],
        'No hold, cancel: rejected'
    );

    # Pending recall of another patron
    $item = $new_item->();
    my $recall = $recall_on->($item);
    is_deeply( $checkout->($item), [ 201, undef ], 'Pending recall, no choice: checked out' );
    is( $recall->get_from_storage->status, 'requested', 'The pending recall is kept' );

    $item   = $new_item->();
    $recall = $recall_on->($item);
    is_deeply(
        $checkout->( $item, { recall_action => 'cancel' } ), [ 201, undef ],
        'Pending recall, cancel: checked out'
    );
    is( $recall->get_from_storage->status, 'cancelled', 'The pending recall is cancelled' );

    $item = $new_item->();
    $recall_on->($item);
    is_deeply(
        $checkout->( $item, { recall_action => 'revert' } ), [ 400, 'revert_recall_requires_waiting_recall' ],
        'Pending recall, revert: rejected'
    );
    is( $checked_out->($item), 0, 'Not checked out' );

    # Waiting recall of another patron
    $item = $new_item->();
    my $waiting_recall = $recall_on->( $item, 'waiting' );
    is_deeply( $checkout->($item), [ 400, 'recall_handling_required' ], 'Waiting recall, no choice: rejected' );

    # The recall can be embedded, so clients know whether it is waiting
    $t->get_ok(
        "$url/availability?patron_id=" . $patron->id . "&item_id=" . $item->id => { 'x-koha-embed' => 'recall' } )
        ->status_is(200)
        ->json_is( '/confirms/recalled/recall/status' => 'waiting', 'The recall is embedded in the availability' );
    $t->post_ok( $url => { 'x-koha-embed' => 'recall' } => json => { item_id => $item->id, patron_id => $patron->id } )
        ->status_is(412)
        ->json_is( '/confirms/recalled/recall/recall_id' => $waiting_recall->id, 'And in the 412 of the checkout' );

    is_deeply(
        $checkout->( $item, { recall_action => 'keep' } ), [ 400, undef ],
        'Waiting recall, invalid recall_action: rejected by the spec'
    );

    $item   = $new_item->();
    $recall = $recall_on->( $item, 'waiting' );
    is_deeply(
        $checkout->( $item, { recall_action => 'revert' } ), [ 201, undef ],
        'Waiting recall, revert: checked out'
    );
    is( $recall->get_from_storage->status, 'requested', 'The waiting recall is back to requested' );

    # No recall
    is_deeply(
        $checkout->( $new_item->(), { recall_action => 'revert' } ), [ 400, 'recall_handling_not_applicable' ],
        'No recall, revert: rejected'
    );

    $schema->storage->txn_rollback;
};

subtest 'add() checkout attributes tests' => sub {

    plan tests => 34;

    $schema->storage->txn_begin;

    Koha::CirculationRules->set_rules(
        {
            branchcode   => undef,
            categorycode => undef,
            itemtype     => undef,
            rules        => {
                maxissueqty       => 10,
                maxonsiteissueqty => 10,
                issuelength       => 7,
            },
        }
    );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );

    # flags => 2: all circulate permissions
    my $librarian =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 2, branchcode => $library->id } } );
    see_all_patrons($librarian);
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $url = "//" . $librarian->userid . ":$password@/api/v1/checkouts";

    my $patron   = build_patron();
    my $new_item = sub { return $builder->build_sample_item( { library => $library->id } ) };

    my $due     = dt_from_string()->add( days => 10 )->set( hour => 12, minute => 0, second => 0 );
    my $due_str = output_pref( { dt => $due, dateformat => 'rfc3339' } );

    # SpecifyDueDate
    t::lib::Mocks::mock_preference( 'SpecifyDueDate', 0 );
    my $item = $new_item->();
    $t->post_ok( $url => json => { item_id => $item->id, patron_id => $patron->id, due_date => $due_str } )
        ->status_is(400)
        ->json_is( '/error_code' => 'due_date_not_allowed', 'due_date requires SpecifyDueDate' );
    $t->get_ok( "$url/availability?patron_id="
            . $patron->id
            . "&item_id="
            . $item->id
            . "&due_date="
            . ( $due_str =~ s/\+/%2B/gr ) )
        ->status_is(400)
        ->json_is( '/error_code' => 'due_date_not_allowed', 'Also on the availability check' );

    t::lib::Mocks::mock_preference( 'SpecifyDueDate', 1 );

    # AllowSetAutomaticRenewal and the patron's opt-out
    t::lib::Mocks::mock_preference( 'AllowSetAutomaticRenewal', 0 );
    $t->post_ok( $url => json => { item_id => $item->id, patron_id => $patron->id, auto_renew => Mojo::JSON->true } )
        ->status_is(400)
        ->json_is( '/error_code' => 'auto_renew_not_allowed', 'auto_renew requires AllowSetAutomaticRenewal' );

    t::lib::Mocks::mock_preference( 'AllowSetAutomaticRenewal', 1 );
    $patron->autorenew_checkouts(0)->store;
    $t->post_ok( $url => json => { item_id => $item->id, patron_id => $patron->id, auto_renew => Mojo::JSON->true } )
        ->status_is(400)
        ->json_is( '/error_code' => 'patron_opted_out_of_auto_renewal', 'Not for patrons who opted out' );
    $patron->autorenew_checkouts(1)->store;

    $t->post_ok(
        $url => json => {
            item_id    => $item->id, patron_id => $patron->id, due_date => $due_str,
            auto_renew => Mojo::JSON->true
        }
    )->status_is(201);
    my $checkout = $item->get_from_storage->checkout;
    is( t::lib::Dates::compare( $checkout->date_due, $due ), 0, 'The requested due date is used' );
    is( $checkout->auto_renew,                               1, 'auto_renew is set' );

    # Without a time zone offset, the time is in the Koha time zone
    $item = $new_item->();
    $t->post_ok( $url => json =>
            { item_id => $item->id, patron_id => $patron->id, due_date => $due->strftime('%Y-%m-%dT%H:%M:%S') } )
        ->status_is(201);
    is(
        t::lib::Dates::compare( $item->get_from_storage->checkout->date_due, $due ), 0,
        'A due date without offset is in the Koha time zone'
    );

    # A due date in the past needs confirmation
    my $past     = dt_from_string()->subtract( days => 2 );
    my $past_str = output_pref( { dt => $past, dateformat => 'rfc3339' } );
    $item = $new_item->();
    $t->post_ok( $url => json => { item_id => $item->id, patron_id => $patron->id, due_date => $past_str } )
        ->status_is(412)
        ->json_has( '/confirms/invalid_date', 'A due date in the past needs confirmation' );

    # OnSiteCheckouts
    t::lib::Mocks::mock_preference( 'OnSiteCheckouts', 0 );
    $item = $new_item->();
    $t->post_ok(
        $url => json => { item_id => $item->id, patron_id => $patron->id, onsite_checkout => Mojo::JSON->true } )
        ->status_is(400)
        ->json_is( '/error_code' => 'onsite_checkouts_disabled', 'onsite_checkout requires OnSiteCheckouts' );
    $t->get_ok( "$url/availability?patron_id=" . $patron->id . "&item_id=" . $item->id . "&onsite_checkout=false" )
        ->status_is( 200, 'onsite_checkout=false is not an on-site checkout' );

    t::lib::Mocks::mock_preference( 'OnSiteCheckouts', 1 );
    $t->post_ok(
        $url => json => { item_id => $item->id, patron_id => $patron->id, onsite_checkout => Mojo::JSON->true } )
        ->status_is(201)
        ->json_is( '/onsite_checkout' => Mojo::JSON->true, 'On-site checkout' );
    $checkout = $item->get_from_storage->checkout;
    is(
        t::lib::Dates::compare(
            $checkout->date_due, dt_from_string()->truncate( to => 'day' )->set( hour => 23, minute => 59 )
        ),
        0,
        'An on-site checkout without due date is due at the end of the day'
    );

    $item = $new_item->();
    $t->post_ok(
        $url => json => {
            item_id         => $item->id, patron_id => $patron->id, due_date => $due_str,
            onsite_checkout => Mojo::JSON->true
        }
    )->status_is(201);
    is(
        t::lib::Dates::compare( $item->get_from_storage->checkout->date_due, $due ), 0,
        'An on-site checkout uses the requested due date'
    );

    $schema->storage->txn_rollback;
};

subtest 'add() high holds tests' => sub {

    plan tests => 33;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'SpecifyDueDate',                      1 );
    t::lib::Mocks::mock_preference( 'decreaseLoanHighHolds',               1 );
    t::lib::Mocks::mock_preference( 'decreaseLoanHighHoldsDuration',       3 );
    t::lib::Mocks::mock_preference( 'decreaseLoanHighHoldsValue',          1 );
    t::lib::Mocks::mock_preference( 'decreaseLoanHighHoldsControl',        'static' );
    t::lib::Mocks::mock_preference( 'decreaseLoanHighHoldsIgnoreStatuses', '' );

    Koha::CirculationRules->set_rules(
        {
            branchcode   => undef,
            categorycode => undef,
            itemtype     => undef,
            rules        => {
                maxissueqty      => 10,
                issuelength      => 21,
                reservesallowed  => 99,
                holds_per_record => 99,
            },
        }
    );

    my $library = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );

    # flags => 2: all circulate permissions
    my $librarian =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 2, branchcode => $library->id } } );
    see_all_patrons($librarian);
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $url = "//" . $librarian->userid . ":$password@/api/v1/checkouts";

    my $patron = build_patron();

    # An item with two title level holds of other patrons: high demand
    my $high_demand_item = sub {
        my $item = $builder->build_sample_item( { library => $library->id } );
        for ( 1 .. 2 ) {
            AddReserve(
                {
                    branchcode     => $library->id,
                    borrowernumber => build_patron()->id,
                    biblionumber   => $item->biblionumber,
                }
            );
        }
        return $item;
    };

    # Checks the item out, confirming what is asked. Returns the checkout
    my $checkout = sub {
        my ( $item, $headers, $extra ) = @_;
        my $body = { item_id => $item->id, patron_id => $patron->id, %{ $extra // {} } };
        my $res  = $t->ua->post( $url => $headers // {} => json => $body )->result;
        if ( $res->code == 412 ) {
            my $token = $res->json->{confirmation_token};
            $res = $t->ua->post( "$url?confirmation=$token" => $headers // {} => json => $body )->result;
        }
        is( $res->code, 201, 'Checked out' );
        return $item->get_from_storage->checkout;
    };

    my $today = dt_from_string()->truncate( to => 'day' );
    my $days_from =
        sub { return $today->delta_days( dt_from_string( $_[0] )->truncate( to => 'day' ) )->in_units('days') };

    # Not overridden: the loan period is decreased
    my $item = $high_demand_item->();
    $t->post_ok( $url => json => { item_id => $item->id, patron_id => $patron->id } )
        ->status_is(412)
        ->json_has( '/confirms/high_holds', 'High holds needs confirmation' );
    is( $days_from->( $checkout->($item)->date_due ), 3, 'The decreased due date is applied' );

    # A later requested due date doesn't win over the decreased one
    $item = $high_demand_item->();
    my $later = output_pref( { dt => dt_from_string()->add( days => 10 ), dateformat => 'rfc3339' } );
    is( $days_from->( $checkout->( $item, {}, { due_date => $later } )->date_due ), 3, 'The decreased due date wins' );

    # An earlier requested due date wins
    $item = $high_demand_item->();
    my $earlier = output_pref( { dt => dt_from_string()->add( days => 1 ), dateformat => 'rfc3339' } );
    is( $days_from->( $checkout->( $item, {}, { due_date => $earlier } )->date_due ), 1, 'The earlier due date wins' );

    # Overridden: regular loan period
    $item = $high_demand_item->();
    is(
        $days_from->( $checkout->( $item, { 'x-koha-override' => 'high_holds' } )->date_due ),
        21, 'x-koha-override: high_holds keeps the regular loan period'
    );

    $item = $high_demand_item->();
    is(
        $days_from->( $checkout->( $item, { 'x-koha-override' => 'any' } )->date_due ),
        21, 'x-koha-override: any keeps the regular loan period'
    );

    # Overriding high holds after the 412 doesn't invalidate the token
    $item = $high_demand_item->();
    my $body = { item_id => $item->id, patron_id => $patron->id };
    my $token =
        $t->post_ok( $url => json => $body )->status_is(412)->tx->res->json->{confirmation_token};
    $t->post_ok( "$url?confirmation=$token" => { 'x-koha-override' => 'high_holds' } => json => $body )
        ->status_is( 201, 'The token still covers the confirmations once high holds is overridden' );
    is( $days_from->( $item->get_from_storage->checkout->date_due ), 21, 'Regular loan period' );

    # The reduction is reported on the checkout
    $item  = $high_demand_item->();
    $body  = { item_id => $item->id, patron_id => $patron->id };
    $token = $t->post_ok( $url => json => $body )->status_is(412)->tx->res->json->{confirmation_token};
    $t->post_ok( "$url?confirmation=$token" => json => $body )
        ->status_is(201)
        ->json_is( '/messages/0/message'        => 'due_date_reduced' )
        ->json_is( '/messages/0/payload/reason' => 'high_holds', 'The high holds reduction is reported' );

    # The token is bound to the requested due date
    $item  = $high_demand_item->();
    $body  = { item_id => $item->id, patron_id => $patron->id, due_date => $earlier };
    $token = $t->post_ok( $url => json => $body )->status_is(412)->tx->res->json->{confirmation_token};
    $t->post_ok( "$url?confirmation=$token" => json => { %{$body}, due_date => $later } )
        ->status_is( 412, 'The token is not valid for another due date' );

    # Without force_checkout, high_holds is honoured but any is not
    my $circulator = build_circulator();
    my $avail_url =
          "//"
        . $circulator->userid
        . ":$password@/api/v1/checkouts/availability?patron_id="
        . $patron->id
        . "&item_id="
        . $high_demand_item->()->id;
    $t->get_ok( $avail_url => { 'x-koha-override' => 'high_holds' } )
        ->status_is(200)
        ->json_has( '/warnings/high_holds', 'high_holds does not require force_checkout' );
    $t->get_ok( $avail_url => { 'x-koha-override' => 'any' } )
        ->json_has( '/confirms/high_holds', 'any requires force_checkout for high holds' );

    $schema->storage->txn_rollback;
};

subtest 'add() checkout session tests' => sub {

    plan tests => 16;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AllowFineOverride', 1 );
    t::lib::Mocks::mock_preference( 'noissuescharge',    5 );

    Koha::CirculationRules->set_rules(
        {
            branchcode   => undef,
            categorycode => undef,
            itemtype     => undef,
            rules        => { maxissueqty => 10, issuelength => 7 },
        }
    );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );

    # flags => 2: all circulate permissions
    my $librarian =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 2, branchcode => $library->id } } );
    see_all_patrons($librarian);
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $url = "//" . $librarian->userid . ":$password@/api/v1/checkouts";

    my $category = $builder->build_object(
        {
            class => 'Koha::Patron::Categories',
            value => {
                category_type                          => 'A',
                noissuescharge                         => undef,
                noissueschargeguarantees               => undef,
                noissueschargeguarantorswithguarantees => undef,
            }
        }
    );
    my $new_patron = sub {
        return $builder->build_object(
            { class => 'Koha::Patrons', value => { flags => 0, categorycode => $category->id } } );
    };
    my $add_debt = sub {
        $_[0]->account->add_debit( { amount => 10, interface => 'intranet', type => 'MANUAL' } );
    };

    # Checks out a new item, confirming what is asked if $confirm. Returns
    # [ status of the first request, session token returned ]
    my $checkout = sub {
        my ( $patron, $session, $confirm ) = @_;
        my $item    = $builder->build_sample_item( { library => $library->id } );
        my $headers = $session ? { 'x-koha-checkout-session' => $session } : {};
        my $body    = { item_id => $item->id, patron_id => $patron->id };
        my $res     = $t->ua->post( $url => $headers => json => $body )->result;
        my $first   = $res->code;
        if ( $first == 412 && $confirm ) {
            my $token = $res->json->{confirmation_token};
            $res = $t->ua->post( "$url?confirmation=$token" => $headers => json => $body )->result;
        }
        return [ $first, $res->headers->header('x-koha-checkout-session') ];
    };

    # IssuingInProcess disabled: the debt is asked once per session
    t::lib::Mocks::mock_preference( 'IssuingInProcess', 0 );

    my $patron = $new_patron->();
    $add_debt->($patron);

    my ( $status, $session ) = @{ $checkout->( $patron, undef, 'confirm' ) };
    is( $status, 412, 'The debt needs confirmation' );
    ok( $session, 'The checkout returns a checkout session token' );

    my $next;
    ( $status, $next ) = @{ $checkout->( $patron, $session ) };
    is( $status, 201, 'Within the session, the confirmed debt is not asked again' );
    ok( $next, 'A new token is returned' );

    is( $checkout->( $patron, $next )->[0],     201, 'The new token keeps the session going' );
    is( $checkout->($patron)->[0],              412, 'Without the token, the debt is asked again' );
    is( $checkout->( $patron, 'garbage' )->[0], 412, 'An invalid token is ignored' );

    my $other = $new_patron->();
    $add_debt->($other);
    is( $checkout->( $other, $session )->[0], 412, 'Sessions are bound to the patron' );

    my $item = $builder->build_sample_item( { library => $library->id } );
    $t->get_ok( "$url/availability?patron_id="
            . $patron->id
            . "&item_id="
            . $item->id => { 'x-koha-checkout-session' => $session } )
        ->status_is(200)
        ->json_hasnt( '/confirms/debt', 'The availability check takes the session' )
        ->json_has( '/warnings/debt', 'The debt is reported as a warning' );

    # Debt that appears mid-session is asked once
    $patron = $new_patron->();
    ( $status, $session ) = @{ $checkout->( $patron, undef ) };
    is( $status, 201, 'No debt, checked out' );
    $add_debt->($patron);
    ( $status, $session ) = @{ $checkout->( $patron, $session, 'confirm' ) };
    is( $status,                               412, 'Debt that appears mid-session needs confirmation' );
    is( $checkout->( $patron, $session )->[0], 201, 'Once confirmed, it is not asked again' );

    # IssuingInProcess enabled: within a session, the debt is not checked
    t::lib::Mocks::mock_preference( 'IssuingInProcess', 1 );

    $patron = $new_patron->();
    ( $status, $session ) = @{ $checkout->( $patron, undef ) };
    $add_debt->($patron);
    is( $checkout->( $patron, $session )->[0], 201, 'With IssuingInProcess, the debt is not checked in a session' );

    $schema->storage->txn_rollback;
};

subtest 'add() booked to another patron tests' => sub {

    plan tests => 10;

    $schema->storage->txn_begin;

    Koha::CirculationRules->set_rules(
        {
            branchcode   => undef,
            categorycode => undef,
            itemtype     => undef,
            rules        => {
                maxissueqty => 10,
                issuelength => 21,
            },
        }
    );
    Koha::CirculationRules->set_rules(
        {
            branchcode => undef,
            itemtype   => undef,
            rules      => { bookings_lead_period => 2 },
        }
    );

    my $library = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );

    # flags => 2: all circulate permissions
    my $librarian =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 2, branchcode => $library->id } } );
    see_all_patrons($librarian);
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $url = "//" . $librarian->userid . ":$password@/api/v1/checkouts";

    my $patron = build_patron();
    my $item   = $builder->build_sample_item( { library => $library->id, bookable => 1 } );

    # A booking of another patron starting in 10 days, before the regular due date
    my $start   = dt_from_string()->add( days => 10 )->truncate( to => 'day' );
    my $booking = Koha::Booking->new(
        {
            patron_id         => build_patron()->id,
            biblio_id         => $item->biblionumber,
            item_id           => $item->id,
            pickup_library_id => $library->id,
            start_date        => $start,
            end_date          => $start->clone->add( days => 5 ),
        }
    )->store;

    my $body    = { item_id => $item->id, patron_id => $patron->id };
    my $res     = $t->post_ok( $url => json => $body )->status_is(412)->tx->res->json;
    my $reduced = $start->clone->subtract( days => 2 );
    is( $res->{confirms}->{booked_to_another}->{booking_id}, $booking->id, 'The booking is reported' );
    is(
        t::lib::Dates::compare( $res->{confirms}->{booked_to_another}->{due_date}, $reduced ), 0,
        'The reduced due date is the booking start minus the lead period'
    );

    $t->post_ok( "$url?confirmation=" . $res->{confirmation_token} => json => $body )
        ->status_is(201)
        ->json_is( '/messages/0/message'            => 'due_date_reduced', 'The reduction is reported' )
        ->json_is( '/messages/0/payload/reason'     => 'booked_to_another' )
        ->json_is( '/messages/0/payload/booking_id' => $booking->id );
    is(
        t::lib::Dates::compare( $item->get_from_storage->checkout->date_due, $reduced ), 0,
        'The checkout is due before the booking'
    );

    $schema->storage->txn_rollback;
};

subtest 'add() remember confirmations tests' => sub {

    plan tests => 9;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'CircConfirmItemParts',      1 );
    t::lib::Mocks::mock_preference( 'AllowHoldCheckoutOverride', 1 );

    Koha::CirculationRules->set_rules(
        {
            branchcode   => undef,
            categorycode => undef,
            itemtype     => undef,
            rules        => {
                maxissueqty      => 10,
                issuelength      => 7,
                reservesallowed  => 10,
                holds_per_record => 10,
            },
        }
    );

    my $library = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );

    # flags => 2: all circulate permissions
    my $librarian =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 2, branchcode => $library->id } } );
    see_all_patrons($librarian);
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $url = "//" . $librarian->userid . ":$password@/api/v1/checkouts";

    my $other = build_patron();

    # An item that needs confirmation: accompanying materials
    my $item_with_materials = sub {
        return $builder->build_sample_item( { library => $library->id, materials => 'A CD' } );
    };

    # An item with a pending hold of another patron
    my $item_on_hold = sub {
        my $item = $builder->build_sample_item( { library => $library->id } );
        my $hold_id =
            AddReserve(
            { branchcode => $library->id, borrowernumber => $other->id, biblionumber => $item->biblionumber } );
        return ( $item, $hold_id );
    };

    # Checks the item out. If $query is passed, the 412 is confirmed with it.
    # Returns [ status of the first request, session token returned ]
    my $checkout = sub {
        my ( $patron, $item, $session, $query ) = @_;
        my $headers = $session ? { 'x-koha-checkout-session' => $session } : {};
        my $body    = { item_id => $item->id, patron_id => $patron->id };
        my $res     = $t->ua->post( $url => $headers => json => $body )->result;
        my $first   = $res->code;
        if ( $first == 412 && defined $query ) {
            my $token = $res->json->{confirmation_token};
            $res = $t->ua->post( "$url?confirmation=$token$query" => $headers => json => $body )->result;
        }
        return [ $first, $res->headers->header('x-koha-checkout-session') ];
    };

    # Remembered confirmations are not asked again
    my $patron = build_patron();
    my ( $status, $session ) =
        @{ $checkout->( $patron, $item_with_materials->(), undef, '&remember_confirmations=true' ) };
    is( $status, 412, 'Accompanying materials need confirmation' );
    is( $checkout->( $patron, $item_with_materials->(), $session )->[0], 201, 'Once remembered, not asked again' );
    is( $checkout->( $patron, $item_with_materials->() )->[0],           412, 'Outside the session, asked again' );

    # Not remembered unless asked
    $patron = build_patron();
    ( $status, $session ) = @{ $checkout->( $patron, $item_with_materials->(), undef, '' ) };
    is( $checkout->( $patron, $item_with_materials->(), $session )->[0], 412, 'Not remembered unless asked' );

    # The hold action is remembered too
    $patron = build_patron();
    my ( $item, $hold_id ) = $item_on_hold->();
    ( $status, $session ) =
        @{ $checkout->( $patron, $item, undef, '&hold_action=cancel&remember_confirmations=true' ) };
    is( Koha::Holds->find($hold_id), undef, 'The hold is cancelled' );
    ( $item, $hold_id ) = $item_on_hold->();
    is( $checkout->( $patron, $item, $session )->[0], 201,   'A remembered hold confirmation is not asked again' );
    is( Koha::Holds->find($hold_id),                  undef, 'The remembered hold action is applied' );

    # Hold confirmations are only remembered with an action
    $patron = build_patron();
    ( $item,   $hold_id ) = $item_on_hold->();
    ( $status, $session ) = @{ $checkout->( $patron, $item, undef, '&remember_confirmations=true' ) };
    ok( Koha::Holds->find($hold_id), 'The hold is kept' );
    ( $item, $hold_id ) = $item_on_hold->();
    is( $checkout->( $patron, $item, $session )->[0], 412, 'Without an action, the hold confirmation is asked again' );

    $schema->storage->txn_rollback;
};

subtest "add() fulfills the patron's own recall" => sub {

    plan tests => 6;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'UseRecalls', 'opac' );

    Koha::CirculationRules->set_rules(
        {
            branchcode   => undef,
            categorycode => undef,
            itemtype     => undef,
            rules        => { maxissueqty => 10, issuelength => 7, recalls_allowed => 10 },
        }
    );

    my $library = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );

    # flags => 2: all circulate permissions
    my $librarian =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 2, branchcode => $library->id } } );
    see_all_patrons($librarian);
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $url = "//" . $librarian->userid . ":$password@/api/v1/checkouts";

    my $patron = build_patron();

    for my $item_level ( 1, 0 ) {
        my $item   = $builder->build_sample_item( { library => $library->id } );
        my $recall = Koha::Recall->new(
            {
                patron_id         => $patron->id,
                biblio_id         => $item->biblionumber,
                item_id           => $item_level ? $item->id : undef,
                item_level        => $item_level,
                pickup_library_id => $library->id,
            }
        )->store;
        $recall->set_waiting( { item => $item } );

        $t->post_ok( $url => json => { item_id => $item->id, patron_id => $patron->id } )->status_is(201);
        is(
            $recall->get_from_storage->status, 'fulfilled',
            ( $item_level ? 'An item level' : 'A record level' ) . ' recall of the patron is fulfilled'
        );
    }

    $schema->storage->txn_rollback;
};

subtest 'add() switches an on-site checkout' => sub {

    plan tests => 6;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'OnSiteCheckouts',       1 );
    t::lib::Mocks::mock_preference( 'SwitchOnSiteCheckouts', 1 );

    Koha::CirculationRules->set_rules(
        {
            branchcode   => undef,
            categorycode => undef,
            itemtype     => undef,
            rules        => {
                maxissueqty       => 10,
                maxonsiteissueqty => 10,
                issuelength       => 7,
                renewalsallowed   => 5,
            },
        }
    );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );

    # flags => 2: all circulate permissions
    my $librarian =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 2, branchcode => $library->id } } );
    see_all_patrons($librarian);
    $librarian->set_password( { password => $password, skip_validation => 1 } );

    my $patron = build_patron();
    my $item   = $builder->build_sample_item( { library => $library->id } );

    t::lib::Mocks::mock_userenv( { branchcode => $library->id } );
    AddIssue( $patron, $item->barcode, undef, undef, undef, undef, { onsite_checkout => 1 } );
    my $checkout_id = $item->checkout->id;

    $t->post_ok( "//"
            . $librarian->userid
            . ":$password@/api/v1/checkouts" => json => { item_id => $item->id, patron_id => $patron->id } )
        ->status_is(201)
        ->json_is( '/onsite_checkout' => Mojo::JSON->false, 'The checkout is no longer on-site' );

    my $checkout = $item->get_from_storage->checkout;
    is( $checkout->onsite_checkout, 0,           'The stored checkout is no longer on-site' );
    is( $checkout->renewals_count,  0,           'It was switched, not renewed' );
    is( $checkout->borrowernumber,  $patron->id, 'It is still checked out to the patron' );

    $schema->storage->txn_rollback;
};

subtest 'staff routes patron visibility tests' => sub {

    plan tests => 11;

    $schema->storage->txn_begin;

    my $library         = $builder->build_object( { class => 'Koha::Libraries' } );
    my $foreign_library = $builder->build_object( { class => 'Koha::Libraries' } );

    # Hide patron information outside the group
    my $group = Koha::Library::Group->new( { title => 'Hide patrons', ft_hide_patron_info => 1 } )->store;
    Koha::Library::Group->new( { parent_id => $group->id, branchcode => $library->id } )->store;

    # flags => 2: all circulate permissions, no view_borrower_infos_from_any_libraries
    my $librarian =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 2, branchcode => $library->id } } );
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $userid = $librarian->userid;

    my $patron         = build_patron();
    my $foreign_patron = build_patron();
    $patron->set( { branchcode => $library->id } )->store;
    $foreign_patron->set( { branchcode => $foreign_library->id } )->store;

    my $item = $builder->build_sample_item( { library => $library->id } );

    $t->get_ok( "//$userid:$password@/api/v1/checkouts/availability?patron_id="
            . $foreign_patron->id
            . "&item_id="
            . $item->id )
        ->status_is( 404, 'Availability: patrons the user cannot see are not found' )
        ->json_is( '/error_code' => 'not_found' );

    $t->post_ok(
        "//$userid:$password@/api/v1/checkouts" => json => { patron_id => $foreign_patron->id, item_id => $item->id } )
        ->status_is( 404, 'Checkout: patrons the user cannot see are not found' )
        ->json_is( '/error_code' => 'not_found' );
    ok( !$item->get_from_storage->onloan, 'The item was not checked out' );

    $t->get_ok(
        "//$userid:$password@/api/v1/checkouts/availability?patron_id=" . $patron->id . "&item_id=" . $item->id )
        ->status_is( 200, 'Availability: patrons the user can see are found' );

    $t->post_ok( "//$userid:$password@/api/v1/checkouts" => json => { patron_id => $patron->id, item_id => $item->id } )
        ->status_is( 201, 'Checkout: patrons the user can see are found' );

    $schema->storage->txn_rollback;
};

subtest 'public routes tests' => sub {

    plan tests => 54;

    $schema->storage->txn_begin;

    my $librarian = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 2 } } );
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $userid = $librarian->userid;

    my $patron = build_patron();
    $patron->set_password( { password => $password, skip_validation => 1 } );
    my $patron_id     = $patron->id;
    my $patron_userid = $patron->userid;

    my ( %impossible, %confirmation, %alerts );
    my $mocked_circ = Test::MockModule->new('C4::Circulation');
    $mocked_circ->mock(
        'CanBookBeIssued',
        sub { return ( {%impossible}, {%confirmation}, {%alerts}, {} ); }
    );

    my $item    = $builder->build_sample_item;
    my $item_id = $item->id;

    my $availability_url =
        "//$patron_userid:$password@/api/v1/public/checkouts/availability?item_id=$item_id&patron_id=$patron_id";
    my $checkout_url = "//$patron_userid:$password@/api/v1/public/patrons/$patron_id/checkouts";

    # Availability
    $t->get_ok("/api/v1/public/checkouts/availability?item_id=$item_id&patron_id=$patron_id")->status_is(401);
    $t->get_ok("//$userid:$password@/api/v1/public/checkouts/availability?item_id=$item_id&patron_id=$patron_id")
        ->status_is(403);

    $t->get_ok($availability_url)
        ->status_is(200)
        ->json_is( '/blockers' => {} )
        ->json_is( '/confirms' => {} )
        ->json_is( '/warnings' => {} )
        ->json_has('/confirmation_token')
        ->json_hasnt('/forced');

    # Confirmations are promoted to blockers, other patrons' data is removed
    %impossible   = ( WTHDRAWN          => 1 );
    %confirmation = ( ISSUED_TO_ANOTHER => 1, issued_borrowernumber => $librarian->id, RENEW_ISSUE => 1 );
    %alerts       = ( OTHER_CHARGES     => '5.00' );
    $t->get_ok($availability_url)
        ->status_is(200)
        ->json_is( '/blockers' => { WTHDRAWN      => 1, ISSUED_TO_ANOTHER => 1 } )
        ->json_is( '/confirms' => { RENEW_ISSUE   => 1 } )
        ->json_is( '/warnings' => { OTHER_CHARGES => '5.00' } );
    %impossible   = ();
    %confirmation = ();
    %alerts       = ();

    # Hold confirmations are gated by AllowItemsOnHoldCheckoutSCO
    %confirmation = ( RESERVED => 1, RESERVE_WAITING => 1, TRANSFERRED => 1, PROCESSING => 1 );

    t::lib::Mocks::mock_preference( 'AllowItemsOnHoldCheckoutSCO', 0 );
    $t->get_ok($availability_url)->status_is(200)->json_is(
        '/blockers' => {
            RESERVED        => 1,
            RESERVE_WAITING => 1,
            TRANSFERRED     => 1,
            PROCESSING      => 1
        }
    )->json_is( '/confirms' => {} );

    t::lib::Mocks::mock_preference( 'AllowItemsOnHoldCheckoutSCO', 1 );
    $t->get_ok($availability_url)
        ->status_is(200)
        ->json_is( '/blockers' => { RESERVE_WAITING => 1, TRANSFERRED => 1, PROCESSING => 1 } )
        ->json_is( '/confirms' => {} );

    t::lib::Mocks::mock_preference( 'AllowItemsOnHoldCheckoutSCO', 2 );
    $t->get_ok($availability_url)->status_is(200)->json_is( '/blockers' => {} )->json_is( '/confirms' => {} );
    %confirmation = ();

    my $deleted_item    = $builder->build_sample_item;
    my $deleted_item_id = $deleted_item->id;
    $deleted_item->delete;

    # Checkout
    t::lib::Mocks::mock_preference( 'OpacTrustedCheckout', 0 );
    $t->post_ok( "/api/v1/public/patrons/$patron_id/checkouts" => json => { item_id => $item_id } )
        ->status_is(401)
        ->json_is( { error => "Authentication failure." } );
    $t->post_ok( $checkout_url => json => { item_id => $item_id, patron_id => $patron_id } )
        ->status_is(405)
        ->json_is( { error => "Feature disabled", error_code => "FEATURE_DISABLED" } );

    t::lib::Mocks::mock_preference( 'OpacTrustedCheckout', 1 );
    $t->post_ok( "//$userid:$password@/api/v1/public/patrons/$patron_id/checkouts" => json =>
            { item_id => $item_id, patron_id => $patron_id } )
        ->status_is(403)
        ->json_is( { error => "Unprivileged user cannot access another user's resources" } );

    $t->post_ok( $checkout_url => json => { item_id => $deleted_item_id, patron_id => $patron_id } )
        ->status_is(409)
        ->json_is( '/error_code' => 'ITEM_NOT_FOUND' );

    %impossible = ( WTHDRAWN => 1 );
    $t->post_ok( $checkout_url => json => { item_id => $item_id, patron_id => $patron_id } )
        ->status_is(403)
        ->json_is( { error => "Checkout not authorized (WTHDRAWN)" } );
    %impossible = ();

    %confirmation = ( RENEW_ISSUE => 1 );
    $t->post_ok( $checkout_url => json => { item_id => $item_id, patron_id => $patron_id } )
        ->status_is(412)
        ->json_is( { error => "Confirmation error" } );

    $t->get_ok($availability_url)->status_is(200);
    my $token = $t->tx->res->json('/confirmation_token');
    $t->post_ok( "$checkout_url?confirmation=$token" => json => { item_id => $item_id, patron_id => $patron_id } )
        ->status_is(201)
        ->json_is( '/item_id' => $item_id );
    %confirmation = ();

    $item = $builder->build_sample_item;
    $t->post_ok( $checkout_url => json => { item_id => $item->id, patron_id => $patron_id } )
        ->status_is(201)
        ->json_is( '/patron_id' => $patron_id );

    $schema->storage->txn_rollback;
};

subtest 'renew with fine override (x-koha-override: debt_limit)' => sub {
    plan tests => 15;

    $schema->storage->txn_begin;

    # Create a librarian with circulate permission
    my $librarian = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { flags => 2 }     # Superlibrarian
        }
    );
    my $password = 'thePassword123';
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $userid = $librarian->userid;

    # Create a regular patron
    my $patron = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { flags => 0 }
        }
    );

    # Create a branch and set up userenv
    my $branch = $builder->build( { source => 'Branch' } );
    t::lib::Mocks::mock_userenv(
        { branchcode => $branch->{branchcode}, borrowernumber => $librarian->borrowernumber } );

    # Set up circulation rules
    Koha::CirculationRules->set_rules(
        {
            categorycode => undef,
            itemtype     => undef,
            branchcode   => undef,
            rules        => {
                renewalperiod   => 7,
                renewalsallowed => 10,
                issuelength     => 5,
            }
        }
    );

    my $item = $builder->build_sample_item;

    # Check out the item
    my $checkout = AddIssue( $patron, $item->barcode );

    # Set FineNoRenewals to a low amount
    t::lib::Mocks::mock_preference( 'FineNoRenewals', 5 );

    # Add a fine that exceeds the limit
    my $account = Koha::Account->new( { patron_id => $patron->borrowernumber } );
    $account->add_debit(
        {
            amount      => 10.00,
            type        => 'OVERDUE',
            interface   => 'test',
            description => 'Test fine',
            item_id     => $item->itemnumber,
        }
    );

    my $checkout_id = $checkout->id;

    # Test 1: Renewal should be blocked due to excessive fines
    $t->post_ok("//$userid:$password@/api/v1/checkouts/$checkout_id/renewal")
        ->status_is(403)
        ->json_like( '/error' => qr/too_much_owing/ );

    # Test 2: Override should fail when AllowFineOverrideRenewing is disabled
    t::lib::Mocks::mock_preference( 'AllowFineOverrideRenewing', 0 );

    $t->post_ok( "//$userid:$password@/api/v1/checkouts/$checkout_id/renewal" => { 'x-koha-override' => 'debt_limit' } )
        ->status_is(403)
        ->json_like( '/error' => qr/too_much_owing/ );

    # Test 3: Override should succeed when AllowFineOverrideRenewing is enabled
    t::lib::Mocks::mock_preference( 'AllowFineOverrideRenewing', 1 );

    $t->post_ok( "//$userid:$password@/api/v1/checkouts/$checkout_id/renewal" => { 'x-koha-override' => 'debt_limit' } )
        ->status_is(201)
        ->json_has('/due_date');

    # Refresh checkout
    $checkout = Koha::Checkouts->find($checkout_id);

    # Test 4: Test with /renewals endpoint (alternative endpoint)
    # Add another checkout to test the other endpoint
    my $item2        = $builder->build_sample_item;
    my $checkout2    = AddIssue( $patron, $item2->barcode );
    my $checkout2_id = $checkout2->id;

    # Should be blocked without override
    $t->post_ok("//$userid:$password@/api/v1/checkouts/$checkout2_id/renewals")
        ->status_is(403)
        ->json_like( '/error' => qr/too_much_owing/ );

    # Should succeed with override
    $t->post_ok(
        "//$userid:$password@/api/v1/checkouts/$checkout2_id/renewals" => { 'x-koha-override' => 'debt_limit' } )
        ->status_is(201)
        ->json_has('/due_date');

    $schema->storage->txn_rollback;
};

subtest 'list checkouts that have been checked in and the patron has been deleted' => sub {
    plan tests => 6;

    $schema->storage->txn_begin;

    # Create a librarian with circulate permission
    my $librarian = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { flags => 2 }     # Superlibrarian
        }
    );
    my $password = 'thePassword123';
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $userid = $librarian->userid;

    # Create a regular patron
    my $patron = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { flags => 0 }
        }
    );
    my $patron_id = $patron->borrowernumber;

    my $old_checkout = $builder->build_object(
        {
            class => 'Koha::Old::Checkouts',
            value => { borrowernumber => $patron_id }
        }
    );
    my $old_checkout_id = encode_json( { checkout_id => $old_checkout->id } );

    # Test 1: Checkout should be returned
    $t->get_ok("//$userid:$password@/api/v1/checkouts?checked_in=1&q=$old_checkout_id")
        ->status_is(200)
        ->json_is( '/0/patron_id' => $patron_id );

    my $old_checkout_2 = $builder->build_object(
        {
            class => 'Koha::Old::Checkouts',
            value => { borrowernumber => undef }
        }
    );
    my $old_checkout_2_id = encode_json( { checkout_id => $old_checkout_2->id } );

    # Test 2: Checkout should be returned with null patron_id

    $t->get_ok("//$userid:$password@/api/v1/checkouts?checked_in=1&q=$old_checkout_2_id")
        ->status_is(200)
        ->json_is( '/0/patron_id' => undef );

    $schema->storage->txn_rollback;
};

subtest 'renew() with requested due_date and bookings' => sub {
    plan tests => 21;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AllowRenewalLimitOverride', 1 );

    my $librarian = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { flags => 2 }     # circulate
        }
    );
    my $password = 'thePassword123';
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $userid = $librarian->userid;

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $patron  = $builder->build_object( { class => 'Koha::Patrons' } );
    my $patron2 = $builder->build_object( { class => 'Koha::Patrons' } );
    my $item    = $builder->build_sample_item( { library => $library->branchcode, bookable => 1 } );

    Koha::CirculationRules->set_rules(
        {
            branchcode   => $library->branchcode,
            categorycode => $patron->categorycode,
            itemtype     => $item->effective_itemtype,
            rules        => {
                renewalsallowed => 1,
                renewalperiod   => 7,
                issuelength     => 7,
            }
        }
    );

    my $start_date = dt_from_string()->truncate( to => 'minute' );
    my $end_date   = $start_date->clone->add( days => 7 );

    my $booking = $builder->build_object(
        {
            class => 'Koha::Bookings',
            value => {
                patron_id         => $patron->borrowernumber,
                item_id           => $item->itemnumber,
                biblio_id         => $item->biblio->biblionumber,
                pickup_library_id => $library->branchcode,
                start_date        => $start_date,
                end_date          => $end_date,
                status            => 'new',
            }
        }
    );

    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );
    my $checkout = AddIssue( $patron, $item->barcode, $end_date->clone );
    is( $checkout->booking_id, $booking->booking_id, 'Checkout linked to the booking at issue' );
    my $checkout_id = $checkout->issue_id;

    # Renewal with a requested due date syncs the booking end_date
    my $renewal_due = $end_date->clone->add( days => 3 );
    $t->post_ok( "//$userid:$password@/api/v1/checkouts/$checkout_id/renewal" => json =>
            { due_date => output_pref( { dateformat => 'rfc3339', dt => $renewal_due } ) } )
        ->status_is(201)
        ->json_is( '/due_date' => output_pref( { dateformat => 'rfc3339', dt => $renewal_due } ) );

    $booking->discard_changes;
    is(
        dt_from_string( $booking->end_date )->compare($renewal_due), 0,
        'Booking end_date synced to the renewed due date'
    );

    # Renewal count limit reached; renewal_limit override required
    my $second_renewal_due = $end_date->clone->add( days => 5 );
    $t->post_ok( "//$userid:$password@/api/v1/checkouts/$checkout_id/renewal" => json =>
            { due_date => output_pref( { dateformat => 'rfc3339', dt => $second_renewal_due } ) } )
        ->status_is(403)
        ->json_is( '/error_code' => 'too_many' );

    $t->post_ok(
        "//$userid:$password@/api/v1/checkouts/$checkout_id/renewal" => { 'x-koha-override' => 'renewal_limit' } =>
            json => { due_date => output_pref( { dateformat => 'rfc3339', dt => $second_renewal_due } ) } )
        ->status_is(201)
        ->json_is( '/due_date' => output_pref( { dateformat => 'rfc3339', dt => $second_renewal_due } ) );

    $booking->discard_changes;
    is(
        dt_from_string( $booking->end_date )->compare($second_renewal_due), 0,
        'Booking end_date follows the overridden renewal'
    );

    # A requested due date running into the next booking is refused
    my $next_booking = $builder->build_object(
        {
            class => 'Koha::Bookings',
            value => {
                patron_id         => $patron2->borrowernumber,
                item_id           => $item->itemnumber,
                biblio_id         => $item->biblio->biblionumber,
                pickup_library_id => $library->branchcode,
                start_date        => $second_renewal_due->clone->add( days => 3 ),
                end_date          => $second_renewal_due->clone->add( days => 7 ),
                status            => 'new',
            }
        }
    );

    my $clashing_due = $second_renewal_due->clone->add( days => 4 );
    $t->post_ok(
        "//$userid:$password@/api/v1/checkouts/$checkout_id/renewal" => { 'x-koha-override' => 'renewal_limit' } =>
            json => { due_date => output_pref( { dateformat => 'rfc3339', dt => $clashing_due } ) } )
        ->status_is(403)
        ->json_is( '/error_code' => 'booked' );

    $booking->discard_changes;
    $checkout->discard_changes;
    is(
        dt_from_string( $booking->end_date )->compare($second_renewal_due), 0,
        'Booking end_date unchanged after refused renewal'
    );
    is(
        dt_from_string( $checkout->date_due )->compare($second_renewal_due), 0,
        'Checkout due date unchanged after refused renewal'
    );

    # The newer plural endpoint accepts due_date too (same controller)
    my $plural_renewal_due = $second_renewal_due->clone->add( days => 1 );
    $t->post_ok(
        "//$userid:$password@/api/v1/checkouts/$checkout_id/renewals" => { 'x-koha-override' => 'renewal_limit' } =>
            json => { due_date => output_pref( { dateformat => 'rfc3339', dt => $plural_renewal_due } ) } )
        ->status_is(201)
        ->json_is( '/due_date' => output_pref( { dateformat => 'rfc3339', dt => $plural_renewal_due } ) );

    $booking->discard_changes;
    is(
        dt_from_string( $booking->end_date )->compare($plural_renewal_due), 0,
        'Booking end_date synced by a renewal through the plural endpoint'
    );

    $schema->storage->txn_rollback;
};

subtest 'renew() records the renewal_limit override in the action log' => sub {
    plan tests => 6;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AllowRenewalLimitOverride', 1 );
    t::lib::Mocks::mock_preference( 'RenewalLog',                1 );

    my $librarian = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { flags => 2 }     # circulate
        }
    );
    my $password = 'thePassword123';
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $userid = $librarian->userid;

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $patron  = $builder->build_object( { class => 'Koha::Patrons' } );
    my $item    = $builder->build_sample_item( { library => $library->branchcode } );

    Koha::CirculationRules->set_rules(
        {
            branchcode   => $library->branchcode,
            categorycode => $patron->categorycode,
            itemtype     => $item->effective_itemtype,
            rules        => {
                renewalsallowed => 5,
                renewalperiod   => 7,
                issuelength     => 7,
            }
        }
    );

    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );
    my $checkout_id = AddIssue( $patron, $item->barcode )->issue_id;

    my $last_renewal_confirmations = sub {
        my $log = Koha::ActionLogs->search(
            { module   => 'CIRCULATION', action => 'RENEWAL', object => $patron->borrowernumber },
            { order_by => { -desc => 'action_id' } }
        )->next;
        return from_json( $log->info )->{confirmations};
    };

    $t->post_ok("//$userid:$password@/api/v1/checkouts/$checkout_id/renewal")->status_is(201);
    ok(
        !grep( { $_ eq 'RENEWAL_LIMIT' } @{ $last_renewal_confirmations->() } ),
        'No RENEWAL_LIMIT without the override'
    );

    $t->post_ok(
        "//$userid:$password@/api/v1/checkouts/$checkout_id/renewal" => { 'x-koha-override' => 'renewal_limit' } )
        ->status_is(201);
    ok(
        grep( { $_ eq 'RENEWAL_LIMIT' } @{ $last_renewal_confirmations->() } ),
        'RENEWAL_LIMIT logged with the override'
    );

    $schema->storage->txn_rollback;
};

subtest 'renew() with a malformed requested due_date' => sub {
    plan tests => 4;

    $schema->storage->txn_begin;

    my $librarian = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { flags => 2 }     # circulate
        }
    );
    my $password = 'thePassword123';
    $librarian->set_password( { password => $password, skip_validation => 1 } );
    my $userid = $librarian->userid;

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $patron  = $builder->build_object( { class => 'Koha::Patrons' } );
    my $item    = $builder->build_sample_item( { library => $library->branchcode } );

    Koha::CirculationRules->set_rules(
        {
            branchcode   => $library->branchcode,
            categorycode => $patron->categorycode,
            itemtype     => $item->effective_itemtype,
            rules        => {
                renewalsallowed => 1,
                renewalperiod   => 7,
                issuelength     => 7,
            }
        }
    );

    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );
    my $checkout     = AddIssue( $patron, $item->barcode );
    my $checkout_id  = $checkout->issue_id;
    my $original_due = $checkout->date_due;

    $t->post_ok(
        "//$userid:$password@/api/v1/checkouts/$checkout_id/renewal" => json => { due_date => '2026-03-15T10:00:00' }
        )    # Missing the mandatory RFC3339 offset/Z
        ->status_is(400)->json_is( '/error_code' => 'invalid_parameter_value' );

    $checkout->discard_changes;
    is( $checkout->date_due, $original_due, 'Checkout due date unchanged after a rejected due_date' );

    $schema->storage->txn_rollback;
};

sub build_patron {
    my $category = $builder->build_object( { class => 'Koha::Patron::Categories', value => { category_type => 'A' } } );
    return $builder->build_object(
        { class => 'Koha::Patrons', value => { flags => 0, categorycode => $category->id } } );
}

sub build_circulator {

    # circulate_remaining_permissions only, no force_checkout
    my $circulator = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 0 } } );
    $builder->build(
        {
            source => 'UserPermission',
            value  => {
                borrowernumber => $circulator->id,
                module_bit     => 1,
                code           => 'circulate_remaining_permissions',
            },
        }
    );
    $circulator->set_password( { password => $password, skip_validation => 1 } );

    # These tests are not about patron visibility
    see_all_patrons($circulator);

    return $circulator;
}

sub see_all_patrons {
    my ($user) = @_;

    $builder->build(
        {
            source => 'UserPermission',
            value  => {
                borrowernumber => $user->id,
                module_bit     => 4,
                code           => 'view_borrower_infos_from_any_libraries',
            },
        }
    );

    return $user;
}
