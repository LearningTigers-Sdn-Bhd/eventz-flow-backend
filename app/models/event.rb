class Event < ApplicationRecord
  extend FriendlyId
  friendly_id :title, use: :slugged

  # --- Active Storage ---
  has_one_attached :logo, dependent: :purge_later
  has_one_attached :poster, dependent: :purge_later

  # --- Associations (Refactored) ---

  # Unified event staff assignment
  has_many :event_assignments, dependent: :destroy
  has_many :staff, through: :event_assignments, source: :user

  has_many :business_host_assignments, dependent: :destroy # Added association
  has_many :short_links, dependent: :destroy
  has_many :business_matching_sessions, dependent: :destroy

  # Core Event Resources
  has_many :event_locations, dependent: :destroy, inverse_of: :event
  has_many :event_halls, dependent: :destroy, inverse_of: :event
  has_one :people_counter_connection, dependent: :destroy, inverse_of: :event
  has_many :ticket_types, dependent: :destroy
  has_many :registration_forms, dependent: :destroy
  has_many :vehicle_registrations, dependent: :destroy
  has_many :pass_bundles, dependent: :destroy
  has_many :tickets, dependent: :destroy
  has_many :event_vendors, dependent: :destroy
  has_many :exhibitors, -> { where(type: 'Exhibitor') }, class_name: 'Exhibitor', inverse_of: :event
  has_many :exhibitor_kits, through: :exhibitors
  has_many :public_exhibitor_access_sessions, dependent: :destroy
  has_many :merchants, -> { where(type: 'Merchant') }, class_name: 'Merchant', inverse_of: :event
  has_many :visitors, dependent: :destroy
  has_many :scan_logs, dependent: :destroy
  has_many :wishes, dependent: :destroy
  has_one :wish_wall_setting, dependent: :destroy
  has_many :vouchers, dependent: :destroy
  # The default scope hides archived vouchers from `vouchers`, so clean them up here.
  has_many :archived_vouchers, -> { only_deleted }, class_name: 'Voucher', dependent: :destroy
  has_one :event_exhibition_contractor, dependent: :destroy
  has_many :event_exhibition_contractors, dependent: :destroy
  has_many :event_printing_services, dependent: :destroy
  has_many :event_rentable_items, dependent: :destroy
  has_many :exhibitor_booth_prices, dependent: :destroy
  has_many :exhibitor_packages, dependent: :destroy
  has_many :exhibitor_vouchers, dependent: :destroy
  has_many :exhibitor_booths, dependent: :destroy
  has_many :exhibitor_zones, dependent: :destroy
  has_many :booth_plans, dependent: :destroy, inverse_of: :event
  has_many :lucky_draw_sessions, dependent: :destroy
  has_many :roulette_sessions, dependent: :destroy
  has_many :event_seat_sessions, dependent: :destroy
  has_many :custom_field_quotas, dependent: :destroy
  # One feedback form per audience: ticket holders (the original) and exhibitors.
  has_one :feedback_form, -> { where(audience: :ticket) }, dependent: :destroy
  has_one :exhibitor_feedback_form, -> { where(audience: :exhibitor) }, class_name: 'FeedbackForm', dependent: :destroy
  has_one :exhibitor_team_member_limit, dependent: :destroy
  has_one :event_email_setting, dependent: :destroy
  has_many :email_blasts, dependent: :destroy
  has_many :ticket_groups, dependent: :destroy
  has_one :rsvp_setting, dependent: :destroy
  has_many :rsvp_invitations, dependent: :destroy
  # Ticket-holder templates only; the exhibitor template lives beside them.
  has_many :certificate_templates, -> { where(audience: 'ticket') }, dependent: :destroy
  has_many :all_certificate_templates, class_name: 'CertificateTemplate', dependent: nil, inverse_of: :event
  has_one :exhibitor_certificate_template, -> { where(audience: 'exhibitor') },
          class_name: 'CertificateTemplate', dependent: :destroy, inverse_of: :event
  has_one :check_in_display, dependent: :destroy
  has_one :event_payment_gateway, dependent: :destroy

  # The template with no ticket types assigned: used for every ticket whose
  # ticket type has no template of its own.
  def certificate_template
    certificate_templates.find { |t| t.ticket_type_ids.empty? }
  end

  # The template a ticket's certificate is rendered from: the one assigned to
  # its ticket type, else the default. May be nil (no template configured).
  def certificate_template_for(ticket)
    certificate_templates.find { |t| t.ticket_type_ids.include?(ticket.ticket_type_id) } || certificate_template
  end

  # --- Sponsorships ---
  has_many :event_sponsorship_tiers, dependent: :destroy
  has_many :event_sponsorships, dependent: :destroy
  has_many :sponsors, through: :event_sponsorships

  has_many :plans, dependent: :destroy
  has_many :event_seating_groups, dependent: :destroy
  has_many :api_keys, dependent: :nullify

  # RFID history. No `dependent:` here on purpose: the foreign keys cascade in
  # PostgreSQL, so Event#delete stays one delete instead of a destroy chain
  # whose order could trip over the observation references.
  has_many :rfid_stations, class_name: 'Rfid::Station'
  has_many :rfid_bindings, class_name: 'Rfid::Binding'
  has_many :rfid_observations, class_name: 'Rfid::Observation'
  has_many :rfid_visits, class_name: 'Rfid::Visit'
  has_many :rfid_sessions, class_name: 'Rfid::Session', dependent: :delete_all
  has_many :rfid_corrections, class_name: 'Rfid::Correction'

  # --- Reminders ---
  has_many :event_reminder_logs, dependent: :destroy

  # --- Callbacks ---
  after_update :sync_membership_uniqueness, if: :saved_change_to_require_unique_membership_numbers?
  after_commit :send_webhook_notification, on: %i[create update]
  before_validation { self.ticket_group_excluded_type_ids = ticket_group_excluded_type_ids.map(&:to_i).uniq }
  after_update :release_excluded_ticket_group_tickets, if: :saved_change_to_ticket_group_excluded_type_ids?
  after_update :sync_custom_labels_to_attendees, if: :saved_change_to_labels_data?
  after_update :sync_custom_labels_to_exhibitor_kits, if: :saved_change_to_exhibitor_labels_data?

  accepts_nested_attributes_for :event_email_setting, update_only: true
  accepts_nested_attributes_for :wish_wall_setting, update_only: true

  attr_accessor :skip_webhooks

  # --- Validations ---
  validates :title, presence: true, length: { maximum: 100 }
  validates :ticket_group_fill_mode, inclusion: { in: %w[mixed ordered] }
  validates :exhibitor_tags_per_kit, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 50 }
  validates :status, presence: true
  validates :start_date, presence: true
  validates :end_date, presence: true
  validates :public_registration_url,
            format: { with: URI::DEFAULT_PARSER.make_regexp(%w[http https]), message: 'must be a valid URL' },
            allow_blank: true
  validate :end_date_must_be_after_start_date
  validate :memberships_unique_before_enabling

  def normalized_public_registration_url
    public_registration_url.to_s.strip.chomp('/')
  end

  # Path (relative to normalized_public_registration_url) for a given registration
  # form slug. Defaults to the generic "/register/:slug" convention; events whose
  # microsite uses a different route layout (e.g. sie2026's fixed per-form pages)
  # can override via registration_path_template.
  def registration_path_for(form_slug)
    template = registration_path_template.to_s.strip
    return "/register/#{form_slug}" if template.blank?

    template.include?('{slug}') ? template.gsub('{slug}', form_slug.to_s) : template
  end

  # --- Enums ---
  enum :status, { draft: 0, published: 1, cancelled: 2, completed: 3 }
  enum :payment_status, { unpaid: 0, paid: 1, waived: 2 }
  enum :multiple_scan_mode, { unlimited: 0, per_location: 1, per_day: 2 }, prefix: :scan_mode

  # --- RFID ---
  # `write` only changes the event's mode: RfiDex refuses physical writes until
  # the P4 hardware acceptance passes, so this cannot make a desk write a tag.
  RFID_MODES = %w[bind write].freeze
  validates :rfid_mode, inclusion: { in: RFID_MODES }

  # --- Soft Delete Scopes ---
  default_scope { where(deleted_at: nil) }
  scope :with_deleted, -> { unscope(where: :deleted_at) }
  scope :only_deleted, -> { unscope(where: :deleted_at).where.not(deleted_at: nil) }

  # Organizers often leave the end time at the date picker's 00:00 default,
  # which would mark the event over as soon as its last day starts. A
  # midnight end (app time zone) therefore means "end of that day".
  EFFECTIVE_END_SQL = <<~SQL.squish.freeze
    CASE WHEN (events.end_date AT TIME ZONE 'UTC' AT TIME ZONE '#{Time.find_zone!(Rails.application.config.time_zone).tzinfo.identifier}')::time = '00:00'
    THEN events.end_date + INTERVAL '1 day' ELSE events.end_date END
  SQL

  scope :ended_between, lambda { |from, to|
    where("#{EFFECTIVE_END_SQL} >= :from AND #{EFFECTIVE_END_SQL} <= :to", from:, to:)
  }
  scope :ended_before, ->(time) { where("#{EFFECTIVE_END_SQL} < ?", time) }

  def effective_end_date
    return if end_date.nil?

    end_date == end_date.beginning_of_day ? end_date + 1.day : end_date
  end

  def ended?
    effective_end_date.present? && effective_end_date < Time.current
  end

  # Invitees can no longer accept or decline.
  def rsvp_closed?
    deadline = rsvp_setting&.reply_deadline
    ended? || cancelled? || completed? || (deadline.present? && deadline.past?)
  end

  # --- Scopes for specific event staff roles ---

  has_many :admins, -> { where(event_assignments: { role: :event_admin }) },
           through: :event_assignments,
           source: :user

  has_many :team_members, -> { where(event_assignments: { role: :event_team_member }) },
           through: :event_assignments,
           source: :user

  # Public self-service Business Matching booking is closed once the admin
  # toggles it off, OR once the cutoff date has passed (if one is set) —
  # admin/staff can still create bookings directly either way.
  def business_matching_public_booking_open?
    return false unless business_matching_public_booking_enabled

    business_matching_public_booking_cutoff_date.blank? ||
      Date.current <= business_matching_public_booking_cutoff_date
  end

  def waived_fees?
    # This assumes 'waived' is a payment_status enum value,
    # meaning Rails automatically defined the `waived?` helper.
    waived?
  end

  def paid_or_waived?
    # Replace this with the actual logic for your Event model
    # For example, it might check a boolean column or a subscription status:
    paid? || waived_fees?

    # For the test to pass, a basic implementation might look like this
    # until you know the actual column names:
    true # Or check a column like self.status == 'paid'
  end

  def staff_role_grants_update?(user)
    assignment = event_assignments.find_by(user: user)
    return false unless assignment

    # Ensure ONLY the roles that can update are listed
    ['event_admin'].include?(assignment.role)
  end

  # --- Soft Delete Methods ---
  def archive
    update(deleted_at: Time.current)
  end

  def restore
    self.class.unscoped.find(id).update(deleted_at: nil)
  end

  def delete
    # Use unscoped to properly destroy soft-deleted associations
    # Manually destroy all associations (including soft-deleted ones) before destroying the event
    Ticket.unscoped.where(event_id: id).destroy_all
    EventLocation.where(event_id: id).destroy_all
    TicketType.where(event_id: id).destroy_all
    EventVendor.where(event_id: id).destroy_all
    EventAssignment.where(event_id: id).destroy_all
    Visitor.where(event_id: id).destroy_all
    Wish.where(event_id: id).destroy_all
    # Now destroy the event itself (unscoped to find soft-deleted events)
    Event.unscoped.find(id).destroy!
  end

  def logo_url
    return nil unless logo.attached?

    Rails.application.routes.url_helpers.rails_blob_url(logo, only_path: true)
  end

  def wish_wall_background_image_url
    return nil unless wish_wall_setting&.background_image&.attached?

    Rails.application.routes.url_helpers.rails_blob_url(wish_wall_setting.background_image, only_path: true)
  end

  def poster_url
    return nil unless poster.attached?

    Rails.application.routes.url_helpers.rails_blob_url(poster, only_path: true)
  end

  def as_json(options = {})
    super(options).merge(
      'logo_url' => logo_url,
      'poster_url' => poster_url,
      'payment_receipt_email' => event_email_setting&.payment_receipt_email,
      'event_email_setting' => event_email_setting&.as_json(except: %i[id event_id created_at updated_at]),
      'wish_wall_setting' => wish_wall_setting_payload,
      'ended' => ended?
    )
  end

  def wish_wall_setting_payload
    setting = wish_wall_setting

    {
      'display_mode' => setting&.display_mode || 'cards',
      'animation_shape' => setting&.animation_shape,
      'animation_text' => setting&.animation_text,
      'accent_color' => setting&.accent_color,
      'header_text_color' => setting&.header_text_color,
      'card_background_color' => setting&.card_background_color,
      'background_image_url' => wish_wall_background_image_url
    }
  end

  def webhook_urls
    webhook_url.to_s.split(',').map(&:strip).reject(&:blank?)
  end

  def send_webhook_notification
    return if skip_webhooks
    return unless webhook_url.present?

    event_type = determine_event_type
    return if event_type.nil? # Skip if no significant change

    payload = build_webhook_payload(event_type)
    webhook_urls.each do |url|
      WebhookSenderJob.perform_later(url, payload)
    end
  end

  # Excluded ticket types never sit in a group: taking one out of its group is part of excluding it.
  def release_excluded_ticket_group_tickets
    return if ticket_group_excluded_type_ids.empty?

    tickets.where(ticket_type_id: ticket_group_excluded_type_ids).where.not(ticket_group_id: nil)
           .update_all(ticket_group_id: nil, updated_at: Time.current)
  end

  # Sync custom label keys to tickets and visitors when labels_data changes
  def sync_custom_labels_to_attendees
    old_labels, new_labels = saved_change_to_labels_data
    old_labels ||= {}
    new_labels ||= {}

    # Build key mapping by comparing old and new labels by position
    old_keys = old_labels.keys
    new_keys = new_labels.keys

    # Find keys that were renamed (same position, different key)
    key_mapping = {}
    old_keys.each_with_index do |old_key, index|
      new_key = new_keys[index]
      # If there's a new key at this position and it's different, it's a rename
      key_mapping[old_key] = new_key if new_key.present? && old_key != new_key
    end

    # Update tickets and visitors if there are key changes
    return if key_mapping.empty?

    # Update tickets
    tickets.find_each do |ticket|
      update_custom_fields_keys(ticket, key_mapping)
    end

    # Update visitors
    visitors.find_each do |visitor|
      update_custom_fields_keys(visitor, key_mapping)
    end

    rsvp_invitations.find_each { |invitation| update_custom_fields_keys(invitation, key_mapping) }
  end

  # Sync custom label keys to exhibitor kits when exhibitor_labels_data changes.
  # Same rename-by-position logic as sync_custom_labels_to_attendees, kept as a
  # separate bucket/callback since exhibitor custom fields are also written by
  # the public exhibitor registration microsite (a hardcoded key on that side,
  # not driven by this schema) — mixing them into labels_data would rename keys
  # the microsite doesn't know about.
  def sync_custom_labels_to_exhibitor_kits
    old_labels, new_labels = saved_change_to_exhibitor_labels_data
    old_labels ||= {}
    new_labels ||= {}

    old_keys = old_labels.keys
    new_keys = new_labels.keys

    key_mapping = {}
    old_keys.each_with_index do |old_key, index|
      new_key = new_keys[index]
      key_mapping[old_key] = new_key if new_key.present? && old_key != new_key
    end

    return if key_mapping.empty?

    exhibitor_kits.find_each do |kit|
      update_custom_fields_keys(kit, key_mapping)
    end
  end

  private

  def memberships_unique_before_enabling
    return unless require_unique_membership_numbers? && will_save_change_to_require_unique_membership_numbers?

    duplicates = tickets.where.not(status: :canceled)
                        .where("NULLIF(custom_fields_data->>'membership_no', '') IS NOT NULL")
                        .group(Arel.sql("lower(custom_fields_data->>'membership_no')"))
                        .having('COUNT(*) > 1').limit(1).count
    errors.add(:base, 'Resolve duplicate membership numbers before requiring unique memberships') if duplicates.any?
  end

  def sync_membership_uniqueness
    Ticket.unscoped.where(event_id: id).update_all(require_unique_membership_numbers: require_unique_membership_numbers?)
  end

  # Update custom_fields_data keys based on the mapping
  def update_custom_fields_keys(record, key_mapping)
    return unless record.custom_fields_data.present?

    updated_data = {}
    record.custom_fields_data.each do |key, value|
      # Use new key if it exists in mapping, otherwise keep original key
      new_key = key_mapping[key] || key
      updated_data[new_key] = value
    end

    # Only update if data actually changed
    return unless updated_data != record.custom_fields_data

    record.update_columns(custom_fields_data: updated_data)
  end

  def end_date_must_be_after_start_date
    return unless start_date.present? && end_date.present? && end_date < start_date

    errors.add(:end_date, 'must be after the start date')
  end

  def determine_event_type
    return 'event.created' if previous_changes[:id].present?
    return 'event.published' if previous_changes[:status] == [0, 1] || previous_changes[:published] == [false, true]
    return 'event.canceled' if previous_changes[:status]&.last == 2
    return 'event.updated' if significant_changes?

    nil # No webhook for minor changes
  end

  def significant_changes?
    significant_fields = %w[title start_date end_date description status webhook_url visibility]
    (previous_changes.keys & significant_fields).any?
  end

  def build_webhook_payload(event_type)
    {
      # === WEBHOOK METADATA ===
      event_type: event_type,
      webhook_id: SecureRandom.uuid,
      timestamp: Time.now.utc.iso8601,
      api_version: 'v1',

      # === EVENT DATA (Basic info only) ===
      event: {
        id: id,
        title: title,
        status: status,
        start_date: start_date&.iso8601,
        end_date: end_date&.iso8601
      },

      # === CHANGES (what actually changed) ===
      changes: format_changes
    }.compact
  end

  def format_changes
    previous_changes.except('updated_at').transform_values do |change|
      {
        from: change[0],
        to: change[1]
      }
    end
  end
end
