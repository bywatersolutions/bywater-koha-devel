package Koha::Module::Policy::Checkout;

# Copyright 2026 Koha Development Team
#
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
use base 'Koha::Module::Policy';

use C4::Context;
use Koha::BiblioFrameworks;
use Koha::Item::Availability::Checkout;

=head1 NAME

Koha::Module::Policy::Checkout - Policy contract for the checkout module

=head1 SYNOPSIS

    my $policy = Koha::Module::Policy::Checkout->new(
        {
            user    => $patron,
            library => $branchcode,
        }
    );

    # As hashref, serialized as JSON for the page and the policy
    # attribute of API errors. Module keys are under the 'checkout' key.
    my $caps = $policy->to_hashref;

=head1 DESCRIPTION

Defines what the checkout module UI should offer to the current user at the
current library. This is the intersection of system preferences, user
permissions, and library context.

The client reads the policy and uses it to show/hide controls.
The server still enforces every action - this is informational, not an
authorization token.

The keys listed below are returned under the C<checkout> key of the policy
envelope, next to the C<global> namespace inherited from
L<Koha::Module::Policy>. The API contract is described by the
C<checkout_policy> definition.

=head2 Policy keys

=over 4

=item B<force_checkout> - The user can confirm all the confirmations and
override the blockers (I<circulate.force_checkout> permission)

=item B<unforceable_blockers> - Blockers that cannot be overridden, as
L<Koha::Item::Availability::Checkout> applies the I<overrides>. The hold
blockers are listed when I<AllowHoldCheckoutOverride> is disabled.

=item B<fast_cataloging> - A record can be added with fast cataloging for an
unknown barcode: the I<FA> framework exists and is a fast add framework, and
the user has the I<editcatalogue.fast_cataloging> permission

=back

=head1 API

=head2 Methods

=head3 module

    my $module = $policy->module;    # 'checkout'

Returns the module name.

=cut

sub module { return 'checkout' }

=head3 _build_hashref

Builds the policy hashref for the checkout module.

=cut

sub _build_hashref {
    my ($self) = @_;

    my $class = 'Koha::Item::Availability::Checkout';

    my @unforceable = @{ $class->UNFORCEABLE_BLOCKERS };
    push @unforceable, @{ $class->HOLD_KEYS }
        unless C4::Context->preference('AllowHoldCheckoutOverride');

    my $pref = sub { return $self->_boolean( C4::Context->preference(shift) ) };

    return {
        force_checkout       => $self->_boolean( $self->user->has_permission( { circulate => 'force_checkout' } ) ),
        unforceable_blockers => [ sort @unforceable ],

        # Checkout settings
        specify_due_date           => $pref->('SpecifyDueDate'),
        set_automatic_renewal      => $pref->('AllowSetAutomaticRenewal'),
        decrease_loan_high_holds   => $pref->('decreaseLoanHighHolds'),
        onsite_checkouts           => $pref->('OnSiteCheckouts'),
        onsite_checkout_auto_check => $pref->('OnSiteCheckoutAutoCheck'),
        onsite_checkouts_force     => $pref->('OnSiteCheckoutsForce'),

        fast_cataloging => $self->_boolean( $self->_fast_cataloging ),
    };
}

=head3 _fast_cataloging

Whether the user can add a record with fast cataloging, as the legacy
checkout page offers for an unknown barcode.

=cut

sub _fast_cataloging {
    my ($self) = @_;

    return 0
        unless $self->user->has_permission( { editcatalogue => 'fast_cataloging' } );

    my $framework = Koha::BiblioFrameworks->find('FA');

    return $framework && $framework->is_fast_add ? 1 : 0;
}

=head1 AUTHOR

Koha Development Team <https://koha-community.org/>

=cut

1;
