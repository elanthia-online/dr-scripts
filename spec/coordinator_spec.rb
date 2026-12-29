# frozen_string_literal: true

require 'ostruct'
require_relative 'spec_helper'

load_lic_class('coordinator.lic', 'Coordinator')

RSpec.describe Coordinator do
  # Favors are kept by favor check (favor.lic), which honours favor_town and
  # use_favor_altars, not a copy of its logic tied to the Crossing altar.
  describe '#check_favors' do
    def coordinator(settings)
      instance = Coordinator.allocate
      instance.instance_variable_set(:@settings, OpenStruct.new(settings))
      instance
    end

    before do
      allow(DRC).to receive(:wait_for_script_to_complete)
      allow(DRC).to receive(:bput)
      allow(DRCT).to receive(:walk_to)
    end

    it 'runs favor check when favor_goal is set, and sends nothing itself' do
      coordinator(favor_goal: 50, favor_god: 'Kuniyo').check_favors({})

      expect(DRC).to have_received(:wait_for_script_to_complete).with('favor', ['check'])
      expect(DRC).not_to have_received(:bput)
      expect(DRCT).not_to have_received(:walk_to)
    end

    it 'does not start favor with favor_goal: 0, which turns favors off' do
      coordinator(favor_goal: 0, favor_god: 'Kuniyo').check_favors({})

      expect(DRC).not_to have_received(:wait_for_script_to_complete)
    end

    it 'does not start favor without a favor_goal' do
      coordinator(favor_god: 'Kuniyo').check_favors({})

      expect(DRC).not_to have_received(:wait_for_script_to_complete)
    end
  end
end
