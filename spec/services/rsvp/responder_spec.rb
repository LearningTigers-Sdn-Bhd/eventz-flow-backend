require 'rails_helper'

RSpec.describe Rsvp::Responder do
  include ActiveJob::TestHelper

  let(:event) { create(:event, status: :published, use_rsvp: true) }
  let(:free_type) { create(:ticket_type, event: event, price: 0, quantity: 1) }
  let(:invitation) { create(:rsvp_invitation, event: event, email: 'aina@example.com') }

  def answer(value, **options) = described_class.call(invitation, answer: value, via: 'email', **options)

  def ticket_for(email = 'aina@example.com', type: free_type, **attrs)
    create(:ticket, event: event, ticket_type: type, attendee_email: email, attendee_name: "Guest #{Ticket.count}",
                    status: :purchased, payment_status: :paid, **attrs)
  end

  it 'records a decline from someone who never registered' do
    expect(answer('decline', reason: 'Travelling', name: 'Someone else')).to be_success
    expect(invitation.reload).to have_attributes(status: 'declined', decline_reason: 'Travelling', responded_via: 'email', group: 'declined', name: 'Aina Guest')
    expect(invitation.responses.pluck(:answer, :reason)).to eq([['decline', 'Travelling']])
  end

  it 'cancels a free ticket on decline and restores it, with a new ticket email, on accept' do
    invitation
    ticket = ticket_for
    expect(invitation.reload.group).to eq('registered')

    answer('decline')
    expect(ticket.reload).to be_canceled

    expect { answer('accept') }.to change { EmailDelivery.where(mailer_action: 'confirmation_email', related: ticket).count }.by(1)
    expect(ticket.reload).to be_purchased
    expect(invitation.reload).to have_attributes(group: 'registered', decline_reason: nil, canceled_ticket_status: nil)
  end

  it 'does not restore when the seat was given away' do
    invitation
    ticket = ticket_for
    answer('decline')
    ticket_for('other@example.com')

    expect(answer('accept').error).to eq('This event is now full')
    expect(ticket.reload).to be_canceled
    expect(invitation.reload).to be_declined
  end

  it 'never restores a ticket the organizer cancelled' do
    invitation
    ticket = ticket_for
    ticket.update!(status: :canceled)

    answer('accept')
    expect(ticket.reload).to be_canceled
    expect(invitation.reload.group).to eq('accepted')
  end

  it 'records a decline but keeps a paid ticket for the organizer to handle' do
    invitation
    ticket = ticket_for(type: create(:ticket_type, event: event, price: 50))
    answer('decline')
    expect(ticket.reload).to be_purchased
    expect(invitation.reload).to be_declined
  end

  it 'keeps tickets that share one email, as it cannot tell whose is whose' do
    free_type.update!(quantity: 5)
    event.update!(allow_multiple_tickets_per_email: true)
    invitation
    tickets = [ticket_for, ticket_for]
    answer('decline')
    expect(tickets.map { |t| t.reload.status }).to eq(%w[purchased purchased])
  end

  it 'never brings back a ticket the organizer cancelled after an earlier decline' do
    invitation
    ticket = ticket_for
    answer('decline')
    ticket.reload.update!(status: :purchased) # the organizer restores it
    answer('accept')
    ticket.reload.update!(status: :canceled) # and later cancels it

    answer('accept')
    expect(ticket.reload).to be_canceled
  end

  it 'never undoes a cancellation or rejection the organizer made after the decline' do
    invitation
    ticket = ticket_for
    answer('decline')
    Ticket.find(ticket.id).update!(status: :canceled) # already cancelled, now by the organizer too

    answer('accept')
    expect(ticket.reload).to be_canceled
    expect(invitation.reload.group).to eq('accepted')
  end

  it 'never brings back a ticket restored and cancelled again before the next answer' do
    invitation
    ticket = ticket_for
    answer('decline')
    Ticket.find(ticket.id).update!(status: :purchased)
    Ticket.find(ticket.id).update!(status: :canceled)

    answer('accept')
    expect(ticket.reload).to be_canceled
  end

  it 'still restores after declining twice with the ticket restored in between' do
    invitation
    ticket = ticket_for
    answer('decline')
    Ticket.find(ticket.id).update!(status: :purchased)
    answer('decline')
    answer('accept')
    expect(ticket.reload).to be_purchased
  end

  it 'finds a ticket bought before the invitation was linked' do
    event.update!(use_rsvp: false)
    ticket = ticket_for
    event.update!(use_rsvp: true)
    answer('decline')
    expect(ticket.reload).to be_canceled
    expect(invitation.reload.ticket).to eq(ticket)
  end

  it 'explains a ticket that cannot be restored' do
    invitation
    ticket_for
    answer('decline')
    allow_any_instance_of(Ticket).to receive(:update!).and_raise(ActiveRecord::RecordNotUnique)
    expect(answer('accept').error).to include('now used by another ticket')

    allow_any_instance_of(Ticket).to receive(:update!).and_raise(ActiveRecord::RecordInvalid.new(Ticket.new.tap { |t| t.errors.add(:base, 'Broken') }))
    expect(answer('accept').error).to eq('Broken')
    expect(invitation.reload).to be_declined
  end

  it 'keeps the name of someone invited without one, and cuts an endless reason' do
    invitation.update!(name: nil)
    answer('decline', name: ' Aina ', reason: 'x' * 5000)
    expect(invitation.reload.name).to eq('Aina')
    expect(invitation.decline_reason.length).to eq(1000)
  end

  it 'does not send a ticket that still has to be paid' do
    invitation
    ticket = ticket_for(payment_status: :pending)
    answer('decline')
    expect { answer('accept') }.not_to change(EmailDelivery, :count)
    expect(ticket.reload).not_to be_canceled
  end

  it 'refuses answers once the event is over, cancelled or completed' do
    %i[cancelled completed].each do |status|
      event.update!(status: status)
      expect(answer('accept').error).to eq('Replies are closed for this event')
    end
    event.update_columns(status: Event.statuses[:published], start_date: 3.days.ago, end_date: 2.days.ago)
    invitation.association(:event).reset
    expect(answer('accept').error).to eq('Replies are closed for this event')
  end

  it 'refuses a decline after check-in' do
    invitation
    ticket_for(checked_in: true, status: :scanned)
    expect(answer('decline').error).to eq('This person has already checked in')
    expect(invitation.reload).to be_accepted
  end

  it 'refuses answers after the deadline and unknown answers' do
    expect(answer('maybe')).not_to be_success
    create(:rsvp_setting, event: event, reply_deadline: 1.hour.ago)
    expect(answer('accept').error).to eq('Replies are closed for this event')
    expect(invitation.reload).to be_no_reply
  end

  it 'ignores repeated and out-of-date replies' do
    answer('accept', external_id: 'r2', replied_at: 1.minute.ago)
    expect(answer('accept', external_id: 'r2', replied_at: 1.minute.ago).outcome).to eq('duplicate')
    expect(answer('decline', external_id: 'r1', replied_at: 5.minutes.ago).outcome).to eq('outdated')
    expect(invitation.reload).to be_accepted
  end
end
