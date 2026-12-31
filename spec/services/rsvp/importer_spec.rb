require 'rails_helper'

RSpec.describe Rsvp::Importer do
  let(:event) { create(:event, use_rsvp: true) }

  it 'adds good rows, skips repeats, reports bad rows and links people who already registered' do
    ticket = create(:ticket, event: event, ticket_type: create(:ticket_type, event: event, price: 0), attendee_email: 'reg@example.com')
    rows = [
      { email: ' New@Example.com ', name: 'New' }, { email: 'new@example.com' },
      { email: 'reg@example.com' }, { email: 'broken' }
    ]
    result = described_class.new(event, rows, created_by: nil).call

    expect(result).to include(created: 2, skipped: 1)
    expect(result[:errors].pluck(:row)).to eq([4])
    expect(event.rsvp_invitations.find_by(email: 'new@example.com').name).to eq('New')
    expect(event.rsvp_invitations.find_by(email: 'reg@example.com')).to have_attributes(ticket: ticket, group: 'registered')
  end

  it 'counts someone added at the same moment by another person as skipped' do
    event = create(:event, status: :published, use_rsvp: true)
    allow_any_instance_of(RsvpInvitation).to receive(:save).and_raise(ActiveRecord::RecordNotUnique)
    result = described_class.new(event, [{ email: 'a@example.com' }], created_by: nil).call
    expect(result).to include(created: 0, skipped: 1, errors: [])
  end
end
