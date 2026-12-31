require 'caxlsx'

module Rsvp
  # The invite list as Excel: everyone, then one sheet per answer.
  class ReportWorkbook
    Kit = Rfid::ReportWorkbook::SheetKit

    LABELS = {
      'no_reply' => ['No reply', nil], 'accepted' => ['Accepted, not registered', :warn],
      'registered' => ['Registered', :good], 'declined' => ['Declined', :bad]
    }.freeze
    CHANNELS = { 'email' => 'Email', 'whatsapp' => 'WhatsApp', 'registration' => 'Registration' }.freeze

    def initialize(event, group: nil, now: Time.current)
      @event = event
      @group = group if LABELS.key?(group)
      @now = now
      @custom_fields = CustomFields.new(event).list
      @invitations = event.rsvp_invitations.includes(:ticket).order(:name, :email).to_a
    end

    def filename = "#{['rsvp', @group, 'event', @event.id].compact.join('-')}.xlsx"

    def call
      package = Axlsx::Package.new(author: 'EventzFlow')
      kit = Kit.new(package)
      sheet(kit, 'All', @invitations) unless @group
      LABELS.slice(*(@group || LABELS.keys)).each do |group, (label, _tone)|
        sheet(kit, label, @invitations.select { |i| i.group == group })
      end
      package.to_stream.read
    end

    private

    def sheet(kit, name, invitations)
      kit.table(kit.claim_name(name), title: "#{@event.title}: RSVP, #{name.downcase}",
                                      subtitle: "#{invitations.size} people. As of #{@now.strftime('%d %b %Y, %H:%M')}.",
                                      columns: columns, rows: invitations.map { |i| row(i) }, empty: 'Nobody here yet.')
    end

    def columns
      [Kit::Column.new('Name', 28, :text), Kit::Column.new('Email', 34, :text), Kit::Column.new('Phone', 18, :text),
       *@custom_fields.map { |field| Kit::Column.new(field[:label], 28, :text) },
       Kit::Column.new('Answer', 24, :text), Kit::Column.new('Answered at', 22, :time12),
       Kit::Column.new('Answered by', 16, :text), Kit::Column.new('Reason', 40, :text), Kit::Column.new('Ticket', 24, :text)]
    end

    def row(invitation)
      [invitation.name.to_s, invitation.email, invitation.phone.to_s,
       *@custom_fields.map { |field| invitation.custom_fields_data[field[:key]].to_s },
       LABELS[invitation.group], invitation.responded_at,
       CHANNELS[invitation.responded_via].to_s, invitation.decline_reason.to_s, ticket_note(invitation)]
    end

    def ticket_note(invitation)
      return 'Not registered' if invitation.ticket.nil?
      return ['Ticket still valid', :warn] if invitation.declined? && invitation.live_ticket

      invitation.live_ticket ? 'Has ticket' : 'Cancelled'
    end
  end
end
