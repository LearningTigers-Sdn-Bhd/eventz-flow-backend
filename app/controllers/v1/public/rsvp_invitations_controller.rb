module V1
  module Public
    # The invitee's personal page, opened from the email or WhatsApp message.
    # The signed token in the link is the only credential.
    class RsvpInvitationsController < ApplicationController
      skip_before_action :authenticate_user!
      skip_before_action :require_verified_email!
      before_action :set_invitation

      # Viewing never records an answer: mail scanners open links too.
      def show
        render json: { success: true, data: payload }
      end

      # POST /v1/public/rsvp_invitations/:token/respond  { answer: accept|decline, reason, name, via }
      def respond
        result = Rsvp::Responder.call(@invitation, answer: params[:answer], reason: params[:reason], name: params[:name],
                                                   via: params[:via] == 'whatsapp' ? 'whatsapp' : 'email')
        return render json: { success: false, message: result.error }, status: :unprocessable_content unless result.success?

        render json: { success: true, data: payload }
      end

      private

      def set_invitation
        @invitation = RsvpInvitation.find_by_token(params[:token])
        return if @invitation&.event&.use_rsvp?

        render json: { success: false, message: 'This invitation link is not valid' }, status: :not_found
      end

      def payload
        event = @invitation.event
        {
          name: @invitation.name, email: @invitation.email, phone: @invitation.phone,
          custom_fields_data: @invitation.custom_fields_data,
          status: @invitation.group, closed: event.rsvp_closed?, reply_deadline: event.rsvp_setting&.reply_deadline,
          registration_url: @invitation.live_ticket ? nil : @invitation.registration_url(params[:token]),
          ticket_public_id: @invitation.live_ticket&.public_id,
          event: { title: event.title, slug: event.slug, start_date: event.start_date, end_date: event.end_date,
                   venue_name: event.venue_name, venue_address: event.venue_address }
        }
      end
    end
  end
end
