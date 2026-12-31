require 'rails_helper'

RSpec.describe 'RSVP sending jobs', type: :job do
  include ActiveJob::TestHelper

  let(:event) { create(:event, status: :published, use_rsvp: true) }
  let!(:setting) { create(:rsvp_setting, event: event) }
  let(:invitation) { create(:rsvp_invitation, event: event) }
  let(:response) { Net::HTTPOK.new('1.1', '200', 'OK') }
  let(:sent) { [] }

  before do
    allow(AiIntegrations::NetworkGuard).to receive(:pick_safe_address).and_return('93.184.216.34')
    http = instance_double(Net::HTTP)
    allow(http).to receive(:request) { |request| sent << request and response }
    allow(Net::HTTP).to receive(:start) { |*_args, **_options, &block| block.call(http) }
  end

  describe SendRsvpInvitationsJob do
    it 'sends once, then a reminder later, and skips WhatsApp without a phone' do
      no_phone = create(:rsvp_invitation, event: event, phone: nil)
      ids = [invitation.id, no_phone.id]
      2.times { described_class.perform_now(event.id, ids, %w[email whatsapp]) }
      expect(EmailDelivery.where(mailer_name: 'RsvpInvitationMailer').count).to eq(2)
      expect(SendRsvpWhatsappJob).to have_been_enqueued.once.with(invitation.id, false, anything)

      travel_to(1.hour.from_now) { described_class.perform_now(event.id, [invitation.id], %w[email]) }
      expect(EmailDelivery.count).to eq(2)

      travel_to(1.hour.from_now) { described_class.perform_now(event.id, [invitation.id], %w[email], true) }
      expect(EmailDelivery.last.subject).to start_with('Reminder: ')
    end

    it 'sends the invitation again, at once and only once, when the first email failed' do
      described_class.perform_now(event.id, [invitation.id], %w[email])
      failed = EmailDelivery.sole
      failed.update!(status: 'failed', failure_reason: 'rate_limit', next_retry_at: 15.minutes.from_now)
      expect(invitation.reload.email_status).to eq('failed')

      2.times { described_class.perform_now(event.id, [invitation.id], %w[email]) }
      expect(EmailDelivery.count).to eq(2)
      expect(EmailDelivery.last.subject).not_to start_with('Reminder: ')
      expect(failed.reload.next_retry_at).to be_nil
      expect(invitation.reload.email_status).to eq('queued')
    end

    it 'still reminds someone whose earlier email arrived, or whose email log was purged' do
      described_class.perform_now(event.id, [invitation.id], %w[email])
      EmailDelivery.sole.update!(status: 'delivered')
      create(:email_delivery, related: invitation, recipient: invitation.email, status: 'failed')
      expect(invitation.reload).to be_contacted

      EmailDelivery.delete_all
      expect(invitation.reload).to have_attributes(contacted?: true, email_status: 'sent')
    end

    it 'does not call a failed WhatsApp message contact' do
      invitation.update!(whatsapp_sent_at: 1.minute.ago, whatsapp_status: 'failed')
      described_class.perform_now(event.id, [invitation.id], %w[whatsapp])
      expect(SendRsvpWhatsappJob).to have_been_enqueued.with(invitation.id, false, anything)
    end
  end

  describe SendRsvpWhatsappJob do
    it 'posts a signed payload with the personal links' do
      described_class.perform_now(invitation.id, false, 'hook-1')

      request = sent.sole
      expect(Rsvp::WebhookSignature.valid?(secret: setting.webhook_secret, body: request.body,
                                           timestamp: request['X-EventzFlow-Timestamp'],
                                           signature: request['X-EventzFlow-Signature'])).to be(true)
      body = JSON.parse(request.body)
      expect(body).to include('event_type' => 'rsvp.invitation', 'webhook_id' => 'hook-1')
      expect(body['data']).to include('invitation_id' => invitation.public_id, 'phone' => '+60123456789')
      expect(body['data']['decline_url']).to include('/rsvp/', 'via=whatsapp', 'answer=decline')
      link = body['data']['rsvp_url'][%r{/rsvp/([^?]+)}, 1]
      expect(link).not_to eq(invitation.token)
      expect(RsvpInvitation.find_by_token(link)).to eq(invitation)
      expect(invitation.reload.whatsapp_status).to eq('sent')
    end

    it 'ignores the result for a number corrected while sending' do
      allow(Net::HTTP).to receive(:start) { RsvpInvitation.find(invitation.id).update!(phone: '+60199999999') and response }
      described_class.perform_now(invitation.id, false, 'hook-1')
      expect(invitation.reload.whatsapp_status).to be_nil
    end

    context 'when the service refuses the request' do
      let(:response) { Net::HTTPBadRequest.new('1.1', '400', 'Bad') }

      it 'marks it failed without retrying' do
        described_class.perform_now(invitation.id, false, 'hook-1')
        expect(invitation.reload).to have_attributes(whatsapp_status: 'failed', whatsapp_error: 'WhatsApp service answered 400')
      end
    end

    context 'when the service is down' do
      let(:response) { Net::HTTPServiceUnavailable.new('1.1', '503', 'Down') }

      it 'retries, then marks it failed' do
        perform_enqueued_jobs { described_class.perform_later(invitation.id, false, 'hook-1') }
        expect(sent.size).to eq(5)
        expect(invitation.reload.whatsapp_status).to eq('failed')
      end
    end

    it 'refuses private addresses' do
      allow(AiIntegrations::NetworkGuard).to receive(:pick_safe_address).and_raise(AiIntegrations::NetworkGuard::Blocked, 'x')
      described_class.perform_now(invitation.id, false, 'hook-1')
      expect(sent).to be_empty
      expect(invitation.reload.whatsapp_status).to eq('failed')
    end
  end
end
