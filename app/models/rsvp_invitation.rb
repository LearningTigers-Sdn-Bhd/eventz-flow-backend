# One person invited to an event by email and/or WhatsApp. Exists before (and
# without) any ticket, so someone who declines without registering is still on record.
# Not to be confused with TicketApplication's RSVP (after approval) or Visitor's (weddings).
class RsvpInvitation < ApplicationRecord
  CHANNELS = %w[email whatsapp].freeze
  UNDELIVERED = %w[failed bounced suppressed skipped].freeze

  belongs_to :event
  belongs_to :ticket, optional: true
  belongs_to :created_by, class_name: 'User', optional: true
  has_many :responses, class_name: 'RsvpResponse', dependent: :delete_all
  # The email log. It outlives the invitation and is purged on its own schedule.
  has_many :email_deliveries, as: :related

  enum :status, { no_reply: 0, accepted: 1, declined: 2 }

  normalizes :email, with: ->(value) { value.to_s.strip.downcase }
  normalizes :name, :phone, with: ->(value) { value.to_s.strip.presence }

  # One link per channel, tied to the address it goes to: correcting that address stops the link a
  # stranger may have received, and leaves the other channel's alone. Hashed, because links are readable.
  generates_token_for(:rsvp) { Digest::SHA256.hexdigest(email).first(16) }
  generates_token_for(:rsvp_whatsapp) { Digest::SHA256.hexdigest(phone.to_s).first(16) }

  # Nobody at the new address was written to yet.
  before_update -> { self.email_sent_at = nil }, if: :email_changed?
  # A new public_id too: buttons in WhatsApp messages answer with it.
  before_update -> { assign_attributes(public_id: SecureRandom.uuid, whatsapp_sent_at: nil, whatsapp_status: nil, whatsapp_error: nil) },
                if: :phone_changed?

  validates :email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }, uniqueness: { scope: :event_id }
  validates :phone, format: { with: /\A[+]?[\d\s\-()]+\z/, message: 'must be a valid phone number' }, allow_nil: true
  validates :name, length: { maximum: 255 }

  # Joined through the ticket, because cancelling or archiving it un-registers the person.
  scope :with_live_ticket, -> { where(ticket_id: Ticket.where.not(status: %i[canceled refunded]).select(:id)) }
  scope :registered, -> { accepted.with_live_ticket }
  scope :not_registered, -> { accepted.where.not(id: with_live_ticket.select(:id)) }
  scope :search, lambda { |text|
    pattern = "%#{sanitize_sql_like(text.to_s.strip)}%"
    where('rsvp_invitations.email ILIKE :q OR rsvp_invitations.name ILIKE :q OR rsvp_invitations.phone ILIKE :q ' \
          'OR EXISTS (SELECT 1 FROM jsonb_each_text(rsvp_invitations.custom_fields_data) field WHERE field.value ILIKE :q)', q: pattern)
  }

  # The groups organizers work with; "accepted" splits by whether they finished registering.
  GROUPS = {
    'no_reply' => ->(scope) { scope.no_reply },
    'accepted' => ->(scope) { scope.not_registered },
    'registered' => ->(scope) { scope.registered },
    'declined' => ->(scope) { scope.declined }
  }.freeze

  def self.in_group(group) = GROUPS.key?(group) ? GROUPS[group].call(all) : all

  def self.find_by_token(token)
    find_by_token_for(:rsvp, token.to_s) || find_by_token_for(:rsvp_whatsapp, token.to_s)
  end

  # The organizer decided about this ticket, so a later "yes" must not undo it.
  def self.forget_cancellation(ticket)
    where(ticket_id: ticket.id).where.not(canceled_ticket_status: nil).update_all(canceled_ticket_status: nil)
  end

  # Links a new ticket to its invitation: by email, else by the personal link they used. Email
  # goes first because links get forwarded.
  # Registering is a yes, so it also replaces an earlier "no".
  def self.link_ticket(ticket, token: nil)
    invitations = ticket.event.rsvp_invitations
    invitation = invitations.find_by(email: ticket.attendee_email.to_s.strip.downcase)
    invitation ||= invitations.find_by_token(token) if token.present?
    invitation&.register!(ticket)
  rescue StandardError => e
    # The ticket is already saved: a failed link must not look like a failed registration.
    Rails.logger.error("[RsvpInvitation] could not link ticket #{ticket.id}: #{e.class} #{e.message}")
  end

  def register!(new_ticket)
    with_lock do
      next if accepted? && live_ticket

      now = Time.current
      changed = !accepted?
      self.responded_at = now if changed
      self.responded_via = 'registration' if changed
      update!(ticket: new_ticket, status: :accepted, decline_reason: nil, canceled_ticket_status: nil)
      responses.create!(answer: 'accept', via: 'registration', replied_at: now) if changed
    end
  end

  def live_ticket
    ticket unless ticket.nil? || ticket.canceled? || ticket.refunded?
  end

  def group
    return status unless accepted?

    live_ticket ? 'registered' : 'accepted'
  end

  # What became of the newest email. email_sent_at only says when it was queued.
  # An email old enough to be purged from the log counts as sent.
  def email_status
    own_deliveries.max_by(&:id)&.status || ('sent' if email_sent_at)
  end

  def email_failed? = UNDELIVERED.include?(email_status)

  # Whether any message got through, or is on its way.
  def contacted?
    emailed = own_deliveries.any? ? own_deliveries.any? { |d| UNDELIVERED.exclude?(d.status) } : email_sent_at.present?
    emailed || (whatsapp_sent_at.present? && whatsapp_status != 'failed')
  end

  def token(via: nil) = generate_token_for(via == 'whatsapp' ? :rsvp_whatsapp : :rsvp)

  # Personal page: EventzFlow's own, unless the event has one on its website. `via` is the channel the link is sent through.
  def rsvp_url(via: nil, answer: nil)
    query = { via: via, answer: answer }.compact.to_query
    page = event.rsvp_setting&.rsvp_page_url || "#{self.class.frontend_url}/rsvp"
    ["#{page}/#{token(via: via)}", query.presence].compact.join('?')
  end

  # Where Accept leads: the event's own link if set, else its registration page. Pass on the token the
  # person came with, so a WhatsApp link never hands out the email one.
  def registration_url(token = self.token)
    base = event.rsvp_setting&.registration_url || self.class.default_registration_url(event)
    # Not parsed: the event's address is free text, and a typo must not break the invitee's page.
    address, fragment = base.split('#', 2)
    [address, address.include?('?') ? '&' : '?', { rsvp: token }.to_query, ("##{fragment}" if fragment)].join
  end

  def self.default_registration_url(event)
    site = event.normalized_public_registration_url.presence || "#{frontend_url}/events/#{event.slug}"
    form = event.registration_forms.active.order(:position, :created_at).first
    form ? "#{site}#{event.registration_path_for(form.slug)}" : site
  end

  def self.frontend_url
    ENV.fetch('FRONTEND_URL', ENV.fetch('APP_FRONTEND_URL', 'http://localhost:3001')).to_s.chomp('/')
  end

  private

  # Emails to an address that was corrected since don't count. Skipped ones carry no address.
  def own_deliveries = email_deliveries.select { |delivery| delivery.recipient.blank? || delivery.recipient.casecmp?(email) }
end
