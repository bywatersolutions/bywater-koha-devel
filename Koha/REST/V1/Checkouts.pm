package Koha::REST::V1::Checkouts;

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

use Mojo::Base 'Mojolicious::Controller';
use Mojo::JSON;

use C4::Context;
use C4::Circulation qw( AddIssue AddRenewal CanBookBeRenewed );
use Koha::Checkouts;
use Koha::Database;
use Koha::DateUtils qw( dt_from_string );

use DateTime;
use Koha::Item::Availability::Checkout;
use Koha::Items;
use Koha::Libraries;
use Koha::Old::Checkouts;
use Koha::Patrons;
use Koha::Recalls;
use Koha::Token;

use Scalar::Util qw( blessed );
use Try::Tiny    qw( catch try );

=head1 NAME

Koha::REST::V1::Checkout

=head1 CONSTANTS

=head2 CHECKOUT_SESSION_EXPIRY_SECONDS

Idle time after which a checkout session ends (see L</_checkout_session>).
Every checkout returns a new token, so the session lasts while checkouts
keep happening.

=cut

use constant CHECKOUT_SESSION_EXPIRY_SECONDS => 1800;    # 30 minutes

=head2 CHECKOUT_SESSION_CONFIRMATIONS

Confirmations that, once confirmed in a checkout session, are not asked
again for the rest of it.

=cut

use constant CHECKOUT_SESSION_CONFIRMATIONS => [qw( debt )];

=head1 API

=head2 Methods

=head3 list

List Koha::Checkout objects

=cut

sub list {
    my $c = shift->openapi->valid_input or return;

    my $checked_in = $c->param('checked_in');
    $c->req->params->remove('checked_in');

    try {
        my $checkouts_set;

        if ($checked_in) {
            $checkouts_set = Koha::Old::Checkouts->new;
        } else {
            $checkouts_set = Koha::Checkouts->new;
        }

        my $checkouts = $c->objects->search($checkouts_set);

        return $c->render(
            status  => 200,
            openapi => $checkouts
        );
    } catch {
        $c->unhandled_exception($_);
    };
}

=head3 get

get one checkout

=cut

sub get {
    my $c = shift->openapi->valid_input or return;

    my $checkout_id = $c->param('checkout_id');

    my $checkout = Koha::Checkouts->find($checkout_id);
    $checkout = Koha::Old::Checkouts->find($checkout_id)
        unless $checkout;

    return $c->render_resource_not_found("Checkout")
        unless $checkout;

    return try {
        return $c->render(
            status  => 200,
            openapi => $c->objects->to_api($checkout),
        );
    } catch {
        $c->unhandled_exception($_);
    };
}

=head3 _check_availability

Internal function to call CanBookBeIssued and return an appropriately filtered
set return

=cut

sub _check_availability {
    my ( $c, $patron, $item ) = @_;

    my $inprocess       = 0;                   # What does this do?
    my $ignore_reserves = 0;                   # Don't ignore reserves
    my $params          = { item => $item };

    my ( $impossible, $confirmation, $alerts, $messages ) = C4::Circulation::CanBookBeIssued(
        $patron,          undef, undef, $inprocess,
        $ignore_reserves, $params
    );

    if ( $c->stash('is_public') ) {

        # Upgrade some confirmations to blockers
        my @should_block = qw/TOO_MANY ISSUED_TO_ANOTHER AGE_RESTRICTION/;

        # Hold-related confirmations are gated by AllowItemsOnHoldCheckoutSCO:
        #   0 = block pending and waiting holds (default)
        #   1 = allow pending holds, block waiting/transit/processing holds
        #   2 = allow pending and waiting/transit/processing holds
        my $hold_pref = C4::Context->preference('AllowItemsOnHoldCheckoutSCO') || 0;
        push @should_block, 'RESERVED'                                 if $hold_pref < 1;
        push @should_block, qw/RESERVE_WAITING TRANSFERRED PROCESSING/ if $hold_pref < 2;

        for my $block (@should_block) {
            if ( exists( $confirmation->{$block} ) ) {
                $impossible->{$block} = $confirmation->{$block};
                delete $confirmation->{$block};
            }
        }

        # Drop the remaining hold confirmations so the caller does not have
        # to resolve a confirmation token for a policy we've already permitted
        for my $allowed (qw/RESERVED RESERVE_WAITING TRANSFERRED PROCESSING/) {
            delete $confirmation->{$allowed};
        }

        # Remove any non-public info that's returned by CanBookBeIssued
        my @restricted_keys =
            qw/issued_borrowernumber issued_cardnumber issued_firstname issued_surname resborrowernumber resbranchcode rescardnumber reserve_id resfirstname resreservedate reswaitingdate ressurname item_notforloan/;
        for my $key (@restricted_keys) {
            delete $confirmation->{$key};
            delete $impossible->{$key};
            delete $alerts->{$key};
            delete $messages->{$key};
        }
    }

    return ( $impossible, $confirmation, { %{$alerts}, %{$messages} } );
}

=head3 get_availability

Controller function that handles retrieval of Checkout availability

=cut

sub get_availability {
    my $c = shift->openapi->valid_input or return;

    return try {

        # Patrons the user is not allowed to see are not found
        my $patron = Koha::Patrons->search_limited->find( $c->param('patron_id') );
        return $c->render_resource_not_found("Patron")
            unless $patron;

        my $item = Koha::Items->find( $c->param('item_id') );
        return $c->render_resource_not_found("Item")
            unless $item;

        my $library_id = $c->_checkout_library_id( $c->param('library_id'), '/query/library_id' )
            or return;

        my $options = $c->_checkout_options(
            {
                due_date        => $c->param('due_date'),
                onsite_checkout => $c->param('onsite_checkout'),
                path            => '/query',
            }
        ) or return;

        my $availability = $c->_checkout_availability(
            {
                item            => $item,
                patron          => $patron,
                library         => $library_id,
                due_date        => $options->{due_date},
                onsite_checkout => $options->{onsite_checkout},
                session         => scalar $c->_checkout_session( $patron, $library_id ),
            }
        );

        return $c->render(
            status  => 200,
            openapi => $c->_availability_to_api( $availability, $c->stash('koha.embed') // {} ),
        );
    } catch {
        $c->unhandled_exception($_);
    };
}

=head3 add

Add a new checkout

=cut

sub add {
    my $c = shift->openapi->valid_input or return;

    my $body      = $c->req->json;
    my $item_id   = $body->{item_id};
    my $patron_id = $body->{patron_id};
    my $barcode   = $body->{external_id};

    # The recall embed applies to the availability (412), not to the checkout
    my $embed        = $c->stash('koha.embed') // {};
    my $embed_recall = delete $embed->{recall};

    return try {

        unless ( $item_id or $barcode ) {
            return $c->render(
                status  => 400,
                openapi => {
                    error      => 'Missing or wrong parameters',
                    error_code => 'item_id_or_external_id_required',
                }
            );
        }

        my $library_id = $c->_checkout_library_id( $body->{library_id}, '/body/library_id' )
            or return;

        my $item;
        if ($item_id) {
            $item = Koha::Items->find($item_id);
        } else {
            $item = Koha::Items->find( { barcode => $barcode } );
        }

        return $c->render_resource_not_found("Item")
            unless $item;

        # check that item matches when barcode and item_id were given
        if (    $item_id
            and $barcode
            and ( $item->barcode ne $barcode or $item->id != $item_id ) )
        {
            return $c->render(
                status  => 409,
                openapi => {
                    error      => 'Item id and external id belong to different items',
                    error_code => 'item_id_not_matching_external_id',
                }
            );
        }

        # Patrons the user is not allowed to see are not found
        my $patron = Koha::Patrons->search_limited->find($patron_id);
        return $c->render_resource_not_found("Patron")
            unless $patron;

        my $options = $c->_checkout_options(
            {
                due_date        => $body->{due_date},
                onsite_checkout => $body->{onsite_checkout},
                path            => '/body',
            }
        ) or return;

        # As on the legacy page, automatic renewal can only be set if allowed,
        # and not for patrons who opted out
        if ( $body->{auto_renew} ) {
            unless ( C4::Context->preference('AllowSetAutomaticRenewal') ) {
                return $c->render(
                    status  => 400,
                    openapi => {
                        error      => 'Setting automatic renewal is not allowed',
                        error_code => 'auto_renew_not_allowed',
                    }
                );
            }
            unless ( $patron->autorenew_checkouts ) {
                return $c->render(
                    status  => 400,
                    openapi => {
                        error      => 'The patron opted out of automatic renewal',
                        error_code => 'patron_opted_out_of_auto_renewal',
                    }
                );
            }
        }

        my $session = $c->_checkout_session( $patron, $library_id );

        my $availability = $c->_checkout_availability(
            {
                item            => $item,
                patron          => $patron,
                library         => $library_id,
                due_date        => $options->{due_date},
                onsite_checkout => $options->{onsite_checkout},
                session         => $session,
            }
        );

        if ( !$availability->available ) {
            return $c->render(
                status  => 403,
                openapi => {
                    error      => 'Checkout blocked',
                    error_code => 'checkout_blocked',
                    blockers   => $availability->blockers,
                }
            );
        }

        if ( $availability->needs_confirmation ) {

            my $token = $c->param('confirmation');

            unless ( $token && $availability->check_token($token) ) {
                return $c->render(
                    status  => 412,
                    openapi => {
                        error      => 'Confirmation required',
                        error_code => 'confirmation_required',
                        %{ $c->_availability_to_api( $availability, { recall => $embed_recall } ) },
                    }
                );
            }
        }

        my $overrides = $availability->legacy_override_params;

        # What to do with the hold or recall of another patron the item has
        my $handling = $c->_hold_and_recall_handling( $availability, $session )
            or return;

        # The high holds rule decreases the loan period unless overridden
        # (high_holds is a warning then), and a booking of another patron
        # starting before the due date shortens it. They win over a later
        # requested date, and are reported as due_date_reduced messages
        my $due_date      = $options->{due_date};
        my $reductions    = [];
        my $confirmed_now = { %{ $availability->confirmations }, %{ $availability->preconfirmed } };
        my $high_holds    = $confirmed_now->{high_holds};
        my $booked        = $confirmed_now->{booked_to_another};
        for my $reduction (
            ( $high_holds ? { reason => 'high_holds', due_date => $high_holds->{returndate} } : () ),
            (
                $booked
                ? {
                    reason => 'booked_to_another', due_date => $booked->{due_date}, booking_id => $booked->{booking_id}
                    }
                : ()
            ),
            )
        {
            my $reduced = dt_from_string( $reduction->{due_date}, 'rfc3339' );
            next if $due_date && DateTime->compare( $reduced, $due_date ) >= 0;
            $due_date   = $reduced;
            $reductions = [$reduction];
        }

        # An on-site checkout of the patron is switched to a regular one
        # (SwitchOnSiteCheckouts), instead of being renewed
        my $switch_onsite_checkout = exists $availability->warnings->{onsite_checkout_will_be_switched} ? 1 : 0;

        # AddIssue reads the library from the user environment
        my $userenv = C4::Context->userenv;
        local $userenv->{branch} = $library_id;

        my $checkout = Koha::Database->new->schema->txn_do(
            sub {
                return AddIssue(
                    $patron,
                    $item->barcode,
                    $due_date,
                    $handling->{hold_action},
                    undef, undef,
                    {
                        onsite_checkout        => $options->{onsite_checkout},
                        auto_renew             => $body->{auto_renew} ? 1 : 0,
                        confirmations          => $overrides->{confirmations},
                        forced                 => $overrides->{forced},
                        cancel_recall          => $handling->{recall_action},
                        recall_id              => $handling->{recall_id},
                        switch_onsite_checkout => $switch_onsite_checkout,
                    }
                );
            }
        );

        unless ($checkout) {
            return $c->render(
                status  => 500,
                openapi => { error => 'Unknown error during checkout', error_code => 'internal_server_error' }
            );
        }

        $checkout->add_message( { message => 'due_date_reduced', type => 'info', payload => $_ } ) for @{$reductions};

        # The query string is left out, as it carries the confirmation token
        $c->res->headers->location( $c->req->url->path->to_string . '/' . $checkout->id );

        # Start or extend the checkout session, remembering what was
        # confirmed: the debt, or everything if asked to (and then the hold
        # and recall actions too)
        my $remember     = $c->param('remember_confirmations') && $c->param('remember_confirmations') ne 'false';
        my $session_keys = { map { $_ => 1 } @{ +CHECKOUT_SESSION_CONFIRMATIONS } };
        my $confirmed    = {
            map  { $_ => 1 } @{ $session ? $session->{confirmed} : [] },
            grep { $remember || $session_keys->{$_} } keys %{ $availability->confirmations }
        };
        my $remembered = {
            map {
                my $action = $remember ? $c->param("${_}_action") : undef;
                $_ => $action // ( $session ? $session->{"${_}_action"} : undef )
            } qw( hold recall )
        };
        $c->res->headers->header(
            'x-koha-checkout-session' => $c->_checkout_session_token(
                $patron,
                $library_id,
                {
                    confirmed     => [ sort keys %{$confirmed} ],
                    hold_action   => $remembered->{hold},
                    recall_action => $remembered->{recall},
                }
            )
        );

        my $response = $c->objects->to_api($checkout);

        # What happened while checking out, as for check-ins
        my $messages = [
            map {
                {
                    message => $_->message,
                    type    => $_->type,
                    ( defined $_->payload ? ( payload => $_->payload ) : () ),
                }
            } @{ $checkout->object_messages }
        ];
        $response->{messages} = $messages if @{$messages};

        return $c->render(
            status  => 201,
            openapi => $response,
        );
    } catch {
        $c->unhandled_exception($_);
    };
}

=head3 public_get_availability

Controller function that handles retrieval of Checkout availability for the
public route (I<OpacTrustedCheckout>)

=cut

sub public_get_availability {
    my $c    = shift->openapi->valid_input or return;
    my $user = $c->stash('koha.user');

    my $patron_id = $c->param('patron_id');

    return if try {
        $c->auth->public($patron_id) if $c->stash('is_public');
        return 0;    # authorization successful, do not "return" after try-catch
    } catch {
        return $c->unhandled_exception($_);
    };

    my $patron = Koha::Patrons->find($patron_id);
    my $item   = Koha::Items->find( $c->param('item_id') );

    my ( $impossible, $confirmation, $warnings ) = $c->_check_availability( $patron, $item );

    my @confirm_keys = sort keys %{$confirmation};
    unshift @confirm_keys, $item->id;
    unshift @confirm_keys, $user->id
        if $user;

    my $token = Koha::Token->new->generate_jwt( { id => join( ':', @confirm_keys ) } );

    my $response = {
        blockers           => $impossible,
        confirms           => $confirmation,
        warnings           => $warnings,
        confirmation_token => $token
    };

    return $c->render( status => 200, openapi => $response );
}

=head3 public_add

Add a new checkout, public route (I<OpacTrustedCheckout>)

=cut

sub public_add {
    my $c    = shift->openapi->valid_input or return;
    my $user = $c->stash('koha.user');

    my $body      = $c->req->json;
    my $item_id   = $body->{item_id};
    my $patron_id = $body->{patron_id};
    my $onsite    = $body->{onsite_checkout};
    my $barcode   = $body->{external_id};

    return try {

        unless ( $item_id or $barcode ) {
            return $c->render(
                status  => 400,
                openapi => {
                    error      => 'Missing or wrong parameters',
                    error_code => 'MISSING_OR_WRONG_PARAMETERS',
                }
            );
        }

        if ( $c->stash('is_public') ) {
            $c->auth->public($patron_id);

            return $c->render(
                status  => 405,
                openapi => {
                    error      => 'Feature disabled',
                    error_code => 'FEATURE_DISABLED'
                }
            ) if !C4::Context->preference('OpacTrustedCheckout');
        }

        my $item;
        if ($item_id) {
            $item = Koha::Items->find($item_id);
        } else {
            $item = Koha::Items->find( { barcode => $barcode } );
        }

        unless ($item) {
            return $c->render(
                status  => 409,
                openapi => {
                    error      => 'Item not found',
                    error_code => 'ITEM_NOT_FOUND',
                }
            );
        }

        # check that item matches when barcode and item_id were given
        if (    $item_id
            and $barcode
            and ( $item->barcode ne $barcode or $item->id != $item_id ) )
        {
            return $c->render(
                status  => 409,
                openapi => {
                    error      => 'Item id and external id belong to different items',
                    error_code => 'ITEM_ID_NOT_MATCHING_EXTERNAL_ID',
                }
            );
        }

        my $patron = Koha::Patrons->find($patron_id);
        unless ($patron) {
            return $c->render(
                status  => 409,
                openapi => {
                    error      => 'Patron not found',
                    error_code => 'PATRON_NOT_FOUND',
                }
            );
        }

        my ( $impossible, $confirmation, $warnings ) = $c->_check_availability( $patron, $item );

        # * Fail for blockers - render 403
        if ( keys %{$impossible} ) {
            my @errors = keys %{$impossible};
            return $c->render(
                status  => 403,
                openapi => { error => "Checkout not authorized (@errors)" }
            );
        }

        # * If confirmation required, check variable set above
        #   and render 412 if variable is false
        if ( keys %{$confirmation} ) {
            my $confirmed = 0;

            # Check for existence of confirmation token
            # and if exists check validity
            if ( my $token = $c->param('confirmation') ) {
                my $confirm_keys = join( ":", sort keys %{$confirmation} );
                $confirm_keys = $user->id . ":" . $item->id . ":" . $confirm_keys;
                $confirmed    = Koha::Token->new->check_jwt( { id => $confirm_keys, token => $token } );
            }

            unless ($confirmed) {
                return $c->render(
                    status  => 412,
                    openapi => { error => "Confirmation error" }
                );
            }
        }

        # Call 'AddIssue'
        my $checkout = AddIssue(
            $patron,
            $item->barcode,
            undef, undef, undef, undef,
            {
                confirmations => [ grep { /^[A-Z_]+$/ } keys %{$confirmation} ],
                forced        => [ keys %{$impossible} ]
            }
        );
        if ($checkout) {
            $c->res->headers->location( $c->req->url->to_string . '/' . $checkout->id );
            return $c->render(
                status  => 201,
                openapi => $c->objects->to_api($checkout),
            );
        } else {
            return $c->render(
                status  => 500,
                openapi => { error => 'Unknown error during checkout' }
            );
        }
    } catch {
        $c->unhandled_exception($_);
    };
}

=head3 get_renewals

List Koha::Checkout::Renewals

=cut

sub get_renewals {
    my $c = shift->openapi->valid_input or return;

    try {
        my $checkout_id = $c->param('checkout_id');

        my $checkout = Koha::Checkouts->find($checkout_id);
        $checkout = Koha::Old::Checkouts->find($checkout_id)
            unless $checkout;

        return $c->render_resource_not_found("Checkout")
            unless $checkout;

        my $renewals_rs = $checkout->renewals;
        my $renewals    = $c->objects->search($renewals_rs);

        return $c->render(
            status  => 200,
            openapi => $renewals
        );
    } catch {
        $c->unhandled_exception($_);
    };
}

=head3 renew

Renew a checkout

=cut

sub renew {
    my $c = shift->openapi->valid_input or return;

    my $checkout_id = $c->param('checkout_id');
    my $seen        = $c->param('seen') || 1;
    my $checkout    = Koha::Checkouts->find($checkout_id);

    return $c->render_resource_not_found("Checkout")
        unless $checkout;

    return try {
        my $body = $c->req->json;
        my $due_date;
        if ( $body && $body->{due_date} ) {
            $due_date = eval { dt_from_string( $body->{due_date}, 'rfc3339' ) };
            return $c->render_invalid_parameter_value( { path => '/body/due_date' } )
                unless $due_date;
        }

        my $overrides = $c->stash('koha.overrides');
        my $override_limit =
            ( $overrides->{renewal_limit} && C4::Context->preference("AllowRenewalLimitOverride") )
            ? 1
            : 0;

        my ( $can_renew, $error ) = CanBookBeRenewed( $checkout->patron, $checkout, $override_limit, undef, $due_date );

        my $confirmations = [];
        push @{$confirmations}, 'RENEWAL_LIMIT' if $override_limit;

        # Check if error is due to excessive fines and override is requested
        if ( !$can_renew && ( $error eq 'too_much_owing' or $error eq 'auto_too_much_owing' ) ) {
            if ( $overrides->{debt_limit} && C4::Context->preference("AllowFineOverrideRenewing") ) {

                # Override is allowed, proceed with renewal
                $can_renew = 1;
                $error     = undef;
            }
        }

        if ( !$can_renew ) {
            return $c->render(
                status  => 403,
                openapi => {
                    error      => "Renewal not authorized ($error)",
                    error_code => $error,
                }
            );
        }

        AddRenewal(
            {
                borrowernumber => $checkout->borrowernumber,
                itemnumber     => $checkout->itemnumber,
                branch         => $checkout->branchcode,
                seen           => $seen,
                datedue        => $due_date,
                confirmations  => $confirmations,
            }
        );
        $checkout = Koha::Checkouts->find($checkout_id);

        $c->res->headers->location( $c->req->url->to_string );
        return $c->render(
            status  => 201,
            openapi => $c->objects->to_api($checkout),
        );
    } catch {
        $c->unhandled_exception($_);
    };
}

=head3 allows_renewal

Checks if the checkout could be renewed and return the related information.

=cut

sub allows_renewal {
    my $c = shift->openapi->valid_input or return;

    my $checkout_id = $c->param('checkout_id');
    my $checkout    = Koha::Checkouts->find($checkout_id);

    return $c->render_resource_not_found("Checkout")
        unless $checkout;

    return try {
        my ( $can_renew, $error ) = CanBookBeRenewed( $checkout->patron, $checkout );

        my $renewable = Mojo::JSON->false;
        $renewable = Mojo::JSON->true if $can_renew;

        my $rule = Koha::CirculationRules->get_effective_rule(
            {
                categorycode => $checkout->patron->categorycode,
                itemtype     => $checkout->item->effective_itemtype,
                branchcode   => $checkout->branchcode,
                rule_name    => 'renewalsallowed',
            }
        );
        return $c->render(
            status  => 200,
            openapi => {
                allows_renewal   => $renewable,
                max_renewals     => $rule->rule_value,
                current_renewals => $checkout->renewals_count,
                unseen_renewals  => $checkout->unseen_renewals,
                error            => $error
            }
        );
    } catch {
        $c->unhandled_exception($_);
    };
}

=head2 Internal methods

=head3 _checkout_library_id

    my $library_id = $c->_checkout_library_id( $library_id, $path ) or return;

Returns the library the checkout takes place at: I<$library_id> if passed,
the logged in user's library otherwise. Renders the error response and
returns undef when I<$library_id> is not a valid library (400), or when the
user cannot act at that library (403, I<library_not_allowed>), as decided by
L<Koha::Patron/can_log_into> (the same check the I<x-koha-library> header
goes through). I<$path> is the parameter path reported in the 400 response.

=cut

sub _checkout_library_id {
    my ( $c, $library_id, $path ) = @_;

    my $user_library_id = C4::Context->userenv->{branch};

    return $user_library_id
        unless defined $library_id;

    my $library = Koha::Libraries->find($library_id);
    unless ($library) {
        $c->render_invalid_parameter_value( { path => $path } );
        return;
    }

    # FIXME: Koha::Libraries has no search_limited yet. Adding one would also
    # limit GET /libraries, as the objects helpers use it when available.
    unless ( $c->stash('koha.user')->can_log_into($library) ) {
        $c->render(
            status  => 403,
            openapi => {
                error      => 'Checkouts are restricted to the logged in library',
                error_code => 'library_not_allowed',
            }
        );
        return;
    }

    return $library_id;
}

=head3 _checkout_availability

    my $availability = $c->_checkout_availability(
        { item => $item, patron => $patron, library => $library_id } );

Returns the L<Koha::Item::Availability::Checkout::Result> for the request,
with the overrides passed in the I<x-koha-override> header.

=cut

sub _checkout_availability {
    my ( $c, $params ) = @_;

    my $session = $params->{session};

    return $params->{item}->checkout_availability(
        {
            patron          => $params->{patron},
            user            => $c->stash('koha.user'),
            library         => $params->{library},
            interface       => 'intranet',
            due_date        => $params->{due_date},
            onsite_checkout => $params->{onsite_checkout},
            in_process      => $session ? 1 : 0,
            preconfirmed    => $c->_session_preconfirmed($session),
            overrides       => $c->stash('koha.overrides') // {},
        }
    );
}

=head3 _availability_to_api

    my $api = $c->_availability_to_api( $availability, $embed );

Returns the API representation of the checkout I<$availability>, with the
requested embeds: I<recall> adds the recall to the C<recalled> confirmation
payload, so clients know its status (e.g. whether it can be reverted).

=cut

sub _availability_to_api {
    my ( $c, $availability, $embed ) = @_;

    my $api = $availability->to_api;

    my $recalled = $api->{confirms}->{recalled};
    if ( $embed->{recall} && ref $recalled eq 'HASH' ) {
        my $recall = Koha::Recalls->find( $recalled->{recall_id} );
        $api->{confirms}->{recalled} = { %{$recalled}, recall => $recall ? $recall->to_api : undef };
    }

    return $api;
}

=head3 _checkout_session

    my $session = $c->_checkout_session( $patron, $library_id );

Returns the checkout session the request belongs to, as a hashref with the
I<confirmed> keys, or undef. The session is passed as the
I<x-koha-checkout-session> request header: the token a previous checkout of
the same patron, by the same user, at the same library returned. An invalid
or expired token, or one for another patron, user or library, is ignored and
a new session starts.

The session remembers the confirmations already confirmed (always the
patron's debt, and all of them when I<remember_confirmations> is passed),
and then the hold and recall actions too. They are not asked again (or are
applied again) for the rest of the session.

Like the legacy checkout page (I<inprocess>, I<debt_confirmed>, the
I<patronSessionConfirmation> cookie), the checks
the legacy page skips after the first checkout are skipped within a session
(see L<Koha::Item::Availability::Checkout/check>).

=cut

sub _checkout_session {
    my ( $c, $patron, $library_id ) = @_;

    my $token = $c->req->headers->header('x-koha-checkout-session');
    return unless $token;

    my $claims = Koha::Token->new->decode_claims($token);
    return
           unless ref $claims eq 'HASH'
        && ( $claims->{purpose}    // '' ) eq 'checkout_session'
        && ( $claims->{patron_id}  // '' ) eq $patron->id
        && ( $claims->{user_id}    // '' ) eq $c->stash('koha.user')->id
        && ( $claims->{library_id} // '' ) eq $library_id
        && ref $claims->{confirmed} eq 'ARRAY';

    return {
        confirmed     => $claims->{confirmed},
        hold_action   => $claims->{hold_action},
        recall_action => $claims->{recall_action},
    };
}

=head3 _session_preconfirmed

    my $keys = $c->_session_preconfirmed($session);

Returns the confirmations the checkout I<$session> already confirmed. Those
of a hold or a recall only if an action for it was remembered too:
otherwise, the user has to choose what to do with it.

=cut

sub _session_preconfirmed {
    my ( $c, $session ) = @_;

    return [] unless $session;

    my $hold_keys = { map { $_ => 1 } @{ Koha::Item::Availability::Checkout->HOLD_KEYS } };

    return [
        grep { ( !$hold_keys->{$_} || $session->{hold_action} ) && ( $_ ne 'recalled' || $session->{recall_action} ) }
            @{ $session->{confirmed} } ];
}

=head3 _checkout_session_token

    my $token = $c->_checkout_session_token(
        $patron, $library_id,
        { confirmed => \@keys, hold_action => $action, recall_action => $action }
    );

Returns a checkout session token (JWT) for the I<$patron>, the user and the
library, carrying the I<confirmed> keys and the remembered I<hold_action>
and I<recall_action>. It expires after C<CHECKOUT_SESSION_EXPIRY_SECONDS>.

=cut

sub _checkout_session_token {
    my ( $c, $patron, $library_id, $remembered ) = @_;

    return Koha::Token->new->encode_claims(
        {
            purpose       => 'checkout_session',
            patron_id     => $patron->id,
            user_id       => $c->stash('koha.user')->id,
            library_id    => $library_id,
            confirmed     => $remembered->{confirmed},
            hold_action   => $remembered->{hold_action},
            recall_action => $remembered->{recall_action},
        },
        { expires => time + CHECKOUT_SESSION_EXPIRY_SECONDS }
    );
}

=head3 _checkout_options

    my $options = $c->_checkout_options(
        {
            due_date        => $due_date,           # ISO 8601 / RFC3339 string
            onsite_checkout => $onsite_checkout,
            path            => '/body',             # or '/query', for errors
        }
    ) or return;

Validates the checkout attributes that change the availability check, and
returns a hashref with I<due_date> (a DateTime, or undef for the loan period
of the circulation rules) and I<onsite_checkout> (0 or 1).

As on the legacy checkout page, I<due_date> requires I<SpecifyDueDate>,
I<onsite_checkout> requires I<OnSiteCheckouts>, and on-site checkouts without
a due date are due at the end of the day.

Renders a 400 and returns nothing if they are not valid.

=cut

sub _checkout_options {
    my ( $c, $params ) = @_;

    # Query parameters are not coerced to booleans
    my $onsite_checkout = $params->{onsite_checkout};
    $onsite_checkout = ( $onsite_checkout && $onsite_checkout ne 'false' ) ? 1 : 0;

    if ( $onsite_checkout && !C4::Context->preference('OnSiteCheckouts') ) {
        $c->render(
            status  => 400,
            openapi => {
                error      => 'On-site checkouts are disabled',
                error_code => 'onsite_checkouts_disabled',
            }
        );
        return;
    }

    my $due_date;
    if ( defined $params->{due_date} ) {

        unless ( C4::Context->preference('SpecifyDueDate') ) {
            $c->render(
                status  => 400,
                openapi => {
                    error      => 'Specifying a due date is not allowed',
                    error_code => 'due_date_not_allowed',
                }
            );
            return;
        }

        # Without a time zone offset, the time is in the Koha time zone (as
        # for the return_date of POST /checkins)
        $due_date = eval { dt_from_string( $params->{due_date}, 'iso' ) };
        unless ($due_date) {
            $c->render_invalid_parameter_value( { path => $params->{path} . '/due_date' } );
            return;
        }
    } elsif ($onsite_checkout) {
        $due_date = dt_from_string()->truncate( to => 'day' )->set( hour => 23, minute => 59 );
    }

    return {
        due_date        => $due_date,
        onsite_checkout => $onsite_checkout,
    };
}

=head3 _hold_and_recall_handling

    my $handling = $c->_hold_and_recall_handling( $availability, $session )
        or return;

Validates what the request says to do with the hold or the recall of
another patron the checkout involves (the I<hold_action> and
I<recall_action> query parameters) and returns a hashref with:

=over 4

=item I<hold_action>: C<cancel>, C<revert> or undef, for the hold

=item I<recall_action>: C<cancel>, C<revert> or undef, for the recall

=item I<recall_id>: the id of the recall, whenever there is one (as the
legacy checkout page does)

=back

They are passed to AddIssue.

A hold or recall is involved when its key is among the confirmations or the
overridden blockers: C<reserved>, C<reserve_waiting>, C<transferred> or
C<processing> for holds (waiting unless C<reserved>), C<recalled> for
recalls.

Renders a 400 and returns nothing if the choice is not valid.

=cut

sub _hold_and_recall_handling {
    my ( $c, $availability, $session ) = @_;

    my $involved =
        { %{ $availability->confirmations }, %{ $availability->forced }, %{ $availability->preconfirmed } };

    my ($hold_key) = grep { exists $involved->{$_} } @{ Koha::Item::Availability::Checkout->HOLD_KEYS };
    my $recall_id  = exists $involved->{recalled} ? $involved->{recalled}->{recall_id} : undef;
    my $recall     = defined $recall_id           ? Koha::Recalls->find($recall_id)    : undef;

    my $kinds = {
        hold => {
            involved => defined $hold_key,
            waiting  => defined $hold_key && $hold_key ne 'reserved',
        },
        recall => {
            involved => exists $involved->{recalled},
            waiting  => $recall && $recall->waiting,
        },
    };

    my $action = {};
    for my $kind (qw( hold recall )) {
        my $requested   = $c->param("${kind}_action");
        my $is_involved = $kinds->{$kind}->{involved};
        my $is_waiting  = $kinds->{$kind}->{waiting};

        # The action remembered in the checkout session, if it applies
        my $remembered = $session ? $session->{"${kind}_action"} : undef;
        $requested //= $remembered
            if $remembered && $is_involved && ( $remembered eq 'cancel' || $is_waiting );

        my ( $error, $error_code );
        if ( $requested && !$is_involved ) {
            ( $error, $error_code ) = ( "The item has no $kind of another patron", "${kind}_handling_not_applicable" );
        } elsif ( $requested && $requested eq 'revert' && !$is_waiting ) {
            ( $error, $error_code ) =
                ( "Only a waiting $kind can be reverted", "revert_${kind}_requires_waiting_${kind}" );
        } elsif ( $is_waiting && !$requested ) {
            ( $error, $error_code ) =
                ( "The $kind is waiting: ${kind}_action is required", "${kind}_handling_required" );
        }

        if ($error) {
            $c->render(
                status  => 400,
                openapi => { error => $error, error_code => $error_code },
            );
            return;
        }

        $action->{$kind} = $requested;
    }

    return {
        hold_action   => $action->{hold},
        recall_action => $action->{recall},
        recall_id     => $recall_id,
    };
}

1;
