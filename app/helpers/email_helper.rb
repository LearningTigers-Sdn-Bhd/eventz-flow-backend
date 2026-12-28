# View helpers shared by every mailer template. A template calls `email_page`
# once at the top to pick its colour, icon and heading; the `email` layout and
# the `emails/_*` partials read what it stores.
module EmailHelper
  # accent = buttons, links, badge circle; dark = badge text and dark-mode fill.
  THEMES = {
    green: { accent: '#15803d', dark: '#14532d' },
    amber: { accent: '#b45309', dark: '#78350f' },
    orange: { accent: '#c2410c', dark: '#7c2d12' },
    blue: { accent: '#1d6fb8', dark: '#123f6b' },
    purple: { accent: '#6d28d9', dark: '#3b1a78' },
    teal: { accent: '#0f766e', dark: '#134e4a' },
    slate: { accent: '#334155', dark: '#0f172a' },
    red: { accent: '#b91c1c', dark: '#7f1d1d' },
    violet: { accent: '#5b3fd0', dark: '#33237a' },
    sky: { accent: '#0369a1', dark: '#0c4a6e' }
  }.freeze

  # White outline icons shown in the status badge; the file name is the icon name.
  ICON_DIR = Rails.root.join('app/views/emails/icons')
  ICONS = Dir[ICON_DIR.join('*.png')].map { |path| File.basename(path, '.png') }.freeze

  AUTOMATED_FOOTER = 'This is an automated email from EventzFlow. Please do not reply to this email.'.freeze

  # Sets the colour, icon, badge label, heading and footer for the current email.
  def email_page(type, icon:, label:, title:, tagline: nil, footer: AUTOMATED_FOOTER)
    theme = THEMES.fetch(type)
    raise ArgumentError, "unknown email icon #{icon}" unless ICONS.include?(icon.to_s)

    @email = theme.merge(
      tint: email_mix(theme[:accent], 0.12),
      tint_border: email_mix(theme[:accent], 0.30),
      icon: icon.to_s,
      label: label,
      title: title,
      tagline: tagline,
      footer: footer
    )
    nil
  end

  # Attaches the icon to the email (once) and returns its cid: URL, so it
  # travels with the message instead of being fetched from a server.
  def email_icon_src(name)
    filename = "#{name}.png"
    attachments.inline[filename] = ICON_DIR.join(filename).binread unless attachments[filename]
    attachments[filename].url
  end

  # Blend a hex colour with white; ratio is the share of the colour kept.
  def email_mix(hex, ratio)
    channels = [1, 3, 5].map { |i| ((hex[i, 2].to_i(16) * ratio) + (255 * (1 - ratio))).round }
    format('#%02x%02x%02x', *channels)
  end

  # Link and bank details for finishing a payment, or nil for forms that only
  # take payment during registration.
  def email_payment_info(ticket)
    form = RegistrationForm.for_ticket(ticket) if ticket.payable_by_attendee?
    settings = form&.payment_settings
    return unless settings && (settings['manual'] || settings['pay_later'])

    base_url = ENV.fetch('FRONTEND_URL', ENV.fetch('APP_FRONTEND_URL', 'http://localhost:3001')).to_s.chomp('/')
    bank = if settings['manual']
             # A group's tickets are saved one by one, so its total isn't known yet
             # when the first email goes out. The payment page always has it.
             grouped = ticket.registration_batch_id.present? || ticket.registered_by_email.present?
             amount = grouped ? 'Group total is on the payment page' : format('RM %.2f', ticket.ticket_type.current_price)
             [['Amount', amount], ['Bank', settings['bank_name']], ['Account name', settings['account_name']],
              ['Account number', settings['account_number']]]
           else
             []
           end
    {
      bank: bank,
      action: settings['online'] ? 'Complete payment' : 'Upload your receipt',
      url: "#{base_url}/events/#{ticket.event.slug}/register/#{form.slug}?step=pay&ticket=#{ticket.public_id}"
    }
  end

  # Drops blank rows so optional fields (venue, order id…) vanish cleanly.
  def email_rows(rows)
    rows.reject { |_, value| value.blank? }
  end

  def email_date_range(event)
    start_date = event.start_date.strftime('%B %d, %Y')
    return start_date unless event.end_date.present? && event.end_date.to_date != event.start_date.to_date

    "#{start_date} – #{event.end_date.strftime('%B %d, %Y')}"
  end

  def email_money(currency, amount)
    "#{currency.presence || 'MYR'} #{format('%.2f', amount.to_f)}"
  end
end
