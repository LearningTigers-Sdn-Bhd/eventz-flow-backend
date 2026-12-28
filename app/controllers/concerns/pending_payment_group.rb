# frozen_string_literal: true

# Which unpaid tickets are paid for together: a whole group submission, or one ticket.
module PendingPaymentGroup
  extend ActiveSupport::Concern

  private

  def tickets_to_pay(ticket:, event:)
    return [ticket] unless group_payment?(ticket, ticket.registered_by_email)

    # Someone still waiting for a place owes nothing yet.
    pending_payment_batch_tickets(ticket: ticket, event: event, registered_by_email: ticket.registered_by_email)
      .reject(&:waiting_list) | [ticket]
  end

  # A group whose leader gave no email is tied together by its batch id only.
  def group_payment?(ticket, registered_by_email)
    registered_by_email.present? || (ticket.attendee_email.blank? && ticket.registration_batch_id.present?)
  end

  def pending_payment_batch_tickets(ticket:, event:, registered_by_email:, payment_entity: nil)
    # Group submissions are tied by registration_batch_id — scope to
    # exactly this submission's tickets. Falls back to the old
    # email+ticket_type match only for tickets predating the batch id
    # (nil column, single-ticket submissions with no siblings to find).
    if ticket.registration_batch_id.present?
      return event.tickets.where(
        registration_batch_id: ticket.registration_batch_id,
        payment_status: %i[pending failed],
        status: :pending_payment
      ).to_a
    end

    scope = event.tickets.where(
      registered_by_email: registered_by_email,
      payment_status: %i[pending failed],
      status: :pending_payment
    )

    ticket_type_ids = payment_scope_ticket_type_ids(ticket:, event:, payment_entity:)
    scope = scope.where(ticket_type_id: ticket_type_ids) if ticket_type_ids.present?

    scope.to_a
  end

  def payment_scope_ticket_type_ids(ticket:, event:, payment_entity: nil)
    form_slug = payment_entity.to_h.dig('notes', 'form_slug').to_s.strip.presence
    forms = if form_slug.present?
              form = event.registration_forms.find_by(slug: form_slug)
              form.present? ? [form] : []
            else
              []
            end

    if forms.empty?
      forms = ticket.ticket_type.registration_forms.where(event_id: event.id).to_a
    end

    forms.flat_map(&:ticket_type_ids).uniq.presence || [ticket.ticket_type_id]
  end
end
