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
use Test::More tests => 5;

use t::lib::TestBuilder;
use t::lib::Mocks;

use Koha::BiblioFrameworks;
use Koha::Database;

BEGIN {
    use_ok('Koha::Module::Policy::Checkout');
}

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

subtest 'to_hashref() tests' => sub {

    plan tests => 8;

    $schema->storage->txn_begin;

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $user    = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 0 } } );

    t::lib::Mocks::mock_preference( 'AllowHoldCheckoutOverride', 1 );

    my $policy         = Koha::Module::Policy::Checkout->new( { user => $user, library => $library->branchcode } );
    my $policy_hashref = $policy->to_hashref;

    is( $policy_hashref->{module}, 'checkout', 'The envelope is for the checkout module' );
    is_deeply(
        [ sort keys %{$policy_hashref} ], [qw( checkout global module )],
        'The envelope carries the global and checkout namespaces'
    );

    my $hashref = $policy_hashref->{checkout};

    is( ref( $hashref->{force_checkout} ), 'JSON::PP::Boolean', 'force_checkout is a JSON boolean' );
    is( $hashref->{force_checkout},        0,                   'force_checkout is 0 without the permission' );
    is_deeply(
        $hashref->{unforceable_blockers},
        [qw( no_open_days statistical_patron unknown_barcode )],
        'Holds can be overridden with AllowHoldCheckoutOverride'
    );

    t::lib::Mocks::mock_preference( 'AllowHoldCheckoutOverride', 0 );

    $hashref = Koha::Module::Policy::Checkout->new( { user => $user, library => $library->branchcode } )
        ->to_hashref->{checkout};
    is_deeply(
        $hashref->{unforceable_blockers},
        [qw( no_open_days processing reserve_waiting reserved statistical_patron transferred unknown_barcode )],
        'Holds cannot be overridden without AllowHoldCheckoutOverride'
    );

    $builder->build(
        {
            source => 'UserPermission',
            value  => {
                borrowernumber => $user->borrowernumber,
                module_bit     => 1,
                code           => 'force_checkout',
            },
        }
    );

    $hashref = Koha::Module::Policy::Checkout->new( { user => $user, library => $library->branchcode } )
        ->to_hashref->{checkout};
    is( $hashref->{force_checkout}, 1, 'force_checkout is 1 with the permission' );

    my $superlibrarian = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 1 } } );
    $hashref = Koha::Module::Policy::Checkout->new( { user => $superlibrarian, library => $library->branchcode } )
        ->to_hashref->{checkout};
    is( $hashref->{force_checkout}, 1, 'force_checkout is 1 for a superlibrarian' );

    $schema->storage->txn_rollback;
};

subtest 'checkout settings tests' => sub {

    plan tests => 12;

    $schema->storage->txn_begin;

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $user    = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 0 } } );

    my $settings = {
        specify_due_date           => 'SpecifyDueDate',
        set_automatic_renewal      => 'AllowSetAutomaticRenewal',
        decrease_loan_high_holds   => 'decreaseLoanHighHolds',
        onsite_checkouts           => 'OnSiteCheckouts',
        onsite_checkout_auto_check => 'OnSiteCheckoutAutoCheck',
        onsite_checkouts_force     => 'OnSiteCheckoutsForce',
    };

    for my $value ( 0, 1 ) {
        t::lib::Mocks::mock_preference( $_, $value ) for values %{$settings};
        my $hashref = Koha::Module::Policy::Checkout->new( { user => $user, library => $library->branchcode } )
            ->to_hashref->{checkout};
        for my $key ( sort keys %{$settings} ) {
            is( $hashref->{$key}, $value, "$key follows $settings->{$key} ($value)" );
        }
    }

    $schema->storage->txn_rollback;
};

subtest 'fast_cataloging tests' => sub {

    plan tests => 4;

    $schema->storage->txn_begin;

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $user    = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 0 } } );

    my $fast_cataloging = sub {
        return Koha::Module::Policy::Checkout->new( { user => $user, library => $library->branchcode } )
            ->to_hashref->{checkout}->{fast_cataloging};
    };

    Koha::BiblioFrameworks->search( { frameworkcode => 'FA' } )->delete;
    my $framework = $builder->build_object(
        { class => 'Koha::BiblioFrameworks', value => { frameworkcode => 'FA', is_fast_add => 1 } } );

    is( $fast_cataloging->(), 0, 'Not without the permission' );

    $builder->build(
        {
            source => 'UserPermission',
            value  => {
                borrowernumber => $user->borrowernumber,
                module_bit     => 9,
                code           => 'fast_cataloging',
            },
        }
    );
    is( $fast_cataloging->(), 1, 'With the permission and the FA framework' );

    $framework->is_fast_add(0)->store;
    is( $fast_cataloging->(), 0, 'Not if FA is not a fast add framework' );

    $framework->delete;
    is( $fast_cataloging->(), 0, 'Not without the FA framework' );

    $schema->storage->txn_rollback;
};
