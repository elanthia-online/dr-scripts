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

  context 'when the tome cannot be found' do
    before { allow(DRCI).to receive(:exists?).with('kuwinite codex').and_return(false) }

    it 'unpauses the scripts, names the tome and exits without studying' do
      allow(tome).to receive(:pause)

      expect { tome.monitor_routine }.to raise_error(SystemExit)

      expect(DRC).to have_received(:safe_unpause_list).with(['play'])
      expect(DRC).to have_received(:message).with(/Could not find your tome.*kuwinite codex/)
      expect(DRCI).to have_received(:get_item?).once
      expect(DRC).not_to have_received(:bput).with(/^study/, any_args)
    end
  end

  context 'when the tome exists but the GET fails' do
    before { allow(DRCI).to receive(:exists?).with('kuwinite codex').and_return(true) }

    it 'waits 10 seconds before trying again instead of exiting' do
      allow(tome).to receive(:pause).with(10).and_raise(stop_loop)

      expect { tome.monitor_routine }.to raise_error(stop_loop)

      expect(DRC).to have_received(:safe_unpause_list).with(['play'])
      expect(DRC).not_to have_received(:message)
    end
  end
end
