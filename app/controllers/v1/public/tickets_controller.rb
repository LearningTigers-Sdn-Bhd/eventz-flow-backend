# frozen_string_literal: true

module V1
  module Public
    class TicketsController < ApplicationController
      include PendingPaymentGroup

      skip_before_action :authenticate_user!
      skip_before_action :require_verified_email!

      def show
        event = Event.friendly.find(params[:event_slug])
        ticket = event.tickets.includes(:ticket_type, :ticket_group).find_by!(public_id: params[:id])

        data = {
          public_id: ticket.public_id,
          attendee_name: ticket.attendee_name,
          attendee_email: ticket.attendee_email,
          attendee_phone: ticket.attendee_phone,
          role: ticket.role,
          ticket_type: ticket.ticket_type.name,
          price: ticket.ticket_type.current_price,
          payment_status: ticket.payment_status,
          payment_due: payment_due(ticket:, event:),
          event: {
            title: event.title,
            start_date: event.start_date,
            end_date: event.end_date,
            venue_name: event.venue_name,
            logo_url: event.logo_url
          },
          custom_fields_data: ticket.custom_fields_data,
          qr_code_base64: Base64.strict_encode64(QrCodeService.generate_png(ticket.public_id, size: 600))
        }
        # Only for events that use groups; null when this ticket has none (badge printers print it).
        data[:ticket_group] = ticket.ticket_group && { id: ticket.ticket_group.id, name: ticket.ticket_group.name } if event.use_ticket_groups

        render json: { success: true, data: data }
      rescue ActiveRecord::RecordNotFound
        render json: { success: false, message: 'Ticket not found' }, status: :not_found
      end

      private

      # What is still owed, for the whole group when this ticket belongs to one.
      # Other people's ticket ids stay out: an id is their entry QR code.
      def payment_due(ticket:, event:)
        return unless ticket.payable_by_attendee?

        tickets = tickets_to_pay(ticket:, event:)
        {
          amount: tickets.sum { |t| t.ticket_type.current_price },
          people: tickets.size,
          # A failed payment means the organizer turned the receipt down.
          proof_uploaded: ticket.pending? && (ticket.ticket_payment&.payment_proof&.attached? || false)
        }
      end
    end
  end
end
