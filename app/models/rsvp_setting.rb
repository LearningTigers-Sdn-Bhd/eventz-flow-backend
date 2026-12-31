# How an event's RSVP invitations look, where Accept leads, and the WhatsApp
# sender's webhook. The secret signs both directions, so it is encrypted at rest.
class RsvpSetting < ApplicationRecord
  belongs_to :event

  encrypts :webhook_secret

  before_validation { self.webhook_secret ||= SecureRandom.hex(32) }
  before_validation { self.registration_url = registration_url.to_s.strip.presence }
  before_validation { self.rsvp_page_url = rsvp_page_url.to_s.strip.chomp('/').presence }
  before_validation { self.whatsapp_webhook_url = whatsapp_webhook_url.to_s.strip.presence }

  WEB_SCHEMES = (Rails.env.local? ? %w[http https] : %w[https]).freeze
  WEB_URL = /\A#{URI::DEFAULT_PARSER.make_regexp(WEB_SCHEMES)}\z/

  validates :registration_url, :rsvp_page_url, :whatsapp_webhook_url,
            format: { with: WEB_URL, message: 'must be a full https:// address' }, allow_nil: true
  # The invitee's token is added to the end as a path.
  validates :rsvp_page_url, format: { without: /[?#]/, message: 'must not contain ? or #' }, allow_nil: true
  validates :email_subject, length: { maximum: 200 }
  validates :email_message, length: { maximum: 5000 }
  validates :event_id, uniqueness: true

  # Errors use the names on the settings page.
  FIELD_NAMES = { 'rsvp_page_url' => 'Reply page', 'registration_url' => 'Registration page',
                  'whatsapp_webhook_url' => 'WhatsApp webhook address' }.freeze

  def self.human_attribute_name(attribute, options = {}) = FIELD_NAMES[attribute.to_s] || super
end
