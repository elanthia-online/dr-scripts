# frozen_string_literal: true

require_relative 'spec_helper'

# A tome that is no longer on the character (sold, lost, wrong tome_name) made
# monitor_routine spin: GET failed ("What were you referring to?"), the loop
# unpaused the scripts and went straight back to pausing them and trying the
# GET again, about every 1.4 seconds, forever.
RSpec.describe 'Tome#monitor_routine' do
  before(:all) { load_lic_class('tome.lic', 'Tome') }

  let(:stop_loop) { Class.new(StandardError) }

  let(:tome) do
    instance = Tome.allocate
    instance.instance_variable_set(:@passive, true)
    instance.instance_variable_set(:@scholarship_limit, 34)
    instance
  end

  before do
    reset_data
    Tome.class_variable_set(:@@tome, 'kuwinite codex')
    allow(tome).to receive(:should_train?).and_return(true)
    allow(DRStats).to receive(:concentration).and_return(100)
    allow(DRSkill).to receive(:getxp).and_return(0)
    allow(DRC).to receive(:safe_pause_list).and_return(['play'])
    allow(DRC).to receive(:safe_unpause_list)
    allow(DRC).to receive(:message)
    allow(DRC).to receive(:bput)
    allow(DRCI).to receive(:get_item?).and_return(false)
  end

  context 'when TAP says the tome is not there' do
    [
      'What were you referring to?',
      'I could not find what you were referring to.',
      "I don't know what you are referring to."
    ].each do |reply|
      it "unpauses the scripts, names the tome and exits on #{reply.inspect}" do
        allow(DRCI).to receive(:tap).with('kuwinite codex').and_return(reply)
        allow(tome).to receive(:pause)

        expect { tome.monitor_routine }.to raise_error(SystemExit)

        expect(DRC).to have_received(:safe_unpause_list).with(['play'])
        expect(DRC).to have_received(:message).with(/Could not find your tome.*kuwinite codex/)
        expect(DRCI).to have_received(:get_item?).once
        expect(DRCI).to have_received(:tap).once
        expect(DRC).not_to have_received(:bput).with(/^study/, any_args)
      end
    end
  end

  # GET and TAP both fail while webbed or rooted, and DRCI.exists? reads that
  # (or a timed-out TAP) as "not there". That is temporary: wait, don't exit.
  context 'when the GET fails but TAP does not say the tome is missing' do
    {
      'the tome is stowed'        => 'You tap a kuwinite codex inside your satchel.',
      'the character is immobile' => "You don't seem to be able to move to do that.",
      'the TAP times out'         => nil
    }.each do |situation, reply|
      it "waits 10 seconds before trying again when #{situation}" do
        allow(DRCI).to receive(:tap).with('kuwinite codex').and_return(reply)
        allow(tome).to receive(:pause).with(10).and_raise(stop_loop)

        expect { tome.monitor_routine }.to raise_error(stop_loop)

        expect(DRC).to have_received(:safe_unpause_list).with(['play'])
        expect(DRC).not_to have_received(:message)
      end
    end
  end

  # bput reads every game line after its command, so a resumed script's own
  # "What were you referring to?" could answer TAP and end tome.
  context 'when the GET fails' do
    {
      'TAP says the tome is not there' => ['What were you referring to?', SystemExit],
      'TAP finds the tome'             => ['You tap a kuwinite codex inside your satchel.', :stop_loop]
    }.each do |situation, (reply, outcome)|
      it "taps the tome before unpausing the scripts when #{situation}" do
        allow(DRCI).to receive(:tap).with('kuwinite codex') do
          expect(DRC).not_to have_received(:safe_unpause_list)
          reply
        end
        allow(tome).to receive(:pause).with(10).and_raise(stop_loop)
        error = outcome == :stop_loop ? stop_loop : outcome

        expect { tome.monitor_routine }.to raise_error(error)

        expect(DRC).to have_received(:safe_unpause_list).with(['play'])
      end
    end
  end
end
