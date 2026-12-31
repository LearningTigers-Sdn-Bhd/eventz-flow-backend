require 'rails_helper'

RSpec.describe Rsvp::CustomFields do
  let(:event) { create(:event, use_rsvp: true, labels_data: { 'agency' => '', '_hidden' => 'Hidden' }) }

  it 'names fields without a label, joins ticket types, and leaves out closed forms and internal keys' do
    form = create(:registration_form, event: event)
    %w[Speaker Exhibitor].each do |name|
      create(:registration_form_ticket_type, registration_form: form, ticket_type: create(:ticket_type, event: event, name: name),
                                             custom_labels_data: [{ 'key' => 'topic', 'label' => 'Topic' }])
    end
    create(:registration_form, event: event, slug: 'closed', status: :closed, custom_labels_data: [{ 'key' => 'old', 'label' => 'Old' }])

    expect(described_class.new(event).list).to eq(
      [{ key: 'agency', label: 'Agency', only_for: nil }, { key: 'topic', label: 'Topic', only_for: 'Speaker, Exhibitor' }]
    )
  end

  it 'keeps text and numbers only, cut to a sensible length' do
    fields = described_class.new(event)
    expect(fields.clean('agency' => 12)).to eq('agency' => '12')
    expect(fields.clean('agency' => { 'a' => 1 })).to eq({})
    expect(fields.clean('agency' => 'x' * 2000)['agency'].length).to eq(1000)
    expect(fields.clean(nil)).to eq({})
  end
end
