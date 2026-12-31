FactoryBot.define do
  factory :rsvp_invitation do
    event { association(:event, status: :published, use_rsvp: true) }
    sequence(:email) { |n| "guest#{n}@example.com" }
    name { 'Aina Guest' }
    phone { '+60123456789' }
  end

  factory :rsvp_setting do
    event { association(:event, status: :published, use_rsvp: true) }
    whatsapp_webhook_url { 'https://hooks.example.com/rsvp' }
  end
end
