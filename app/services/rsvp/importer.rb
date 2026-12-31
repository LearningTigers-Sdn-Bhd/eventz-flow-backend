module Rsvp
  # Adds people to an event's invite list. Rows already invited are skipped, bad
  # rows are reported with their position, and the good ones are still added.
  class Importer
    MAX_ROWS = 2000

    def initialize(event, rows, created_by:)
      @event = event
      @rows = rows
      @created_by = created_by
    end

    def call
      created = []
      skipped = 0
      errors = []
      @rows.each_with_index do |row, index|
        email = row[:email].to_s.strip.downcase
        next skipped += 1 if known_emails.include?(email)

        invitation = build(row, email)
        if invitation.save
          known_emails << email
          created << invitation
        else
          errors << { row: index + 1, email: email, error: invitation.errors.full_messages.to_sentence }
        end
      rescue ActiveRecord::RecordNotUnique
        # Someone else added them just now.
        skipped += 1
      end
      link_existing_tickets(created)
      { created: created.size, skipped: skipped, errors: errors, ids: created.map(&:id) }
    end

    private

    def known_emails
      @known_emails ||= @event.rsvp_invitations.pluck(:email).to_set
    end

    def build(row, email)
      @event.rsvp_invitations.new(email: email, name: row[:name], phone: row[:phone], created_by: @created_by,
                                  custom_fields_data: custom_fields.clean(row[:custom_fields_data]))
    end

    def custom_fields = @custom_fields ||= CustomFields.new(@event)

    def link_existing_tickets(invitations)
      tickets = @event.tickets.where(attendee_email_norm: invitations.map(&:email)).where.not(status: %i[canceled refunded])
                      .group_by(&:attendee_email_norm)
      invitations.each do |invitation|
        own = tickets[invitation.email]
        invitation.register!(own.first) if own&.one?
      end
    end
  end
end
