# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

load_lic_class('favor.lic', 'CrossingFavor')

RSpec.describe CrossingFavor do
  # Build a CrossingFavor instance without calling initialize (avoids game I/O).
  def build_instance(**overrides)
    instance = CrossingFavor.allocate
    defaults = {
      settings: OpenStruct.new(hometown: 'Crossing'),
      hometown: 'Crossing',
      aspect: 'wolf',
      primer_number: 103,
      npc_name: 'shaman',
      water_holder: 'chalice',
      room: 1234,
      altar_noun: 'granite'
    }
    defaults.merge(overrides).each do |k, v|
      instance.instance_variable_set(:"@#{k}", v)
    end
    instance
  end

  let(:instance) { build_instance }

  before do
    allow(DRC).to receive(:message)
    allow(DRCI).to receive(:stow_hands)
  end

  # ===========================================================================
  # #buy_primer -- one result per DRCT.order_from_npc_result outcome
  # ===========================================================================
  describe '#buy_primer' do
    it 'orders the primer number from the primer NPC without naming a town' do
      allow(DRCT).to receive(:order_from_npc_result).and_return(:bought)

      instance.buy_primer

      expect(DRCT).to have_received(:order_from_npc_result).with('shaman', 103)
    end

    it 'stows the primer and carries on when it was bought' do
      allow(DRCT).to receive(:order_from_npc_result).and_return(:bought)

      expect { instance.buy_primer }.not_to raise_error
      expect(DRCI).to have_received(:stow_hands)
      expect(DRC).not_to have_received(:message)
    end

    {
      no_coins: /Not enough coin to buy a wolf primer from the shaman/,
      hands_full: /hands are full, so could not buy a wolf primer/,
      not_found: /Could not find the shaman to buy a wolf primer/,
      timeout: /No known reply from the shaman to the order for a wolf primer/
    }.each do |result, message|
      it "exits with a message when the result is :#{result}" do
        allow(DRCT).to receive(:order_from_npc_result).and_return(result)

        expect { instance.buy_primer }.to raise_error(SystemExit)
        expect(DRC).to have_received(:message).with(message)
        expect(DRCI).not_to have_received(:stow_hands)
      end
    end
  end

  # ===========================================================================
  # #use_altar -- a failed primer purchase stops the run before the altar
  # ===========================================================================
  describe '#use_altar' do
    before do
      allow(DRCM).to receive(:ensure_copper_on_hand)
      allow(instance).to receive(:get_water)
      allow(DRCT).to receive(:walk_to)
    end

    it 'buys a primer when none is carried' do
      allow(DRCI).to receive(:exists?).with('wolf primer').and_return(false)
      allow(DRCT).to receive(:order_from_npc_result).and_return(:no_coins)

      expect { instance.use_altar }.to raise_error(SystemExit)
      expect(DRCT).to have_received(:order_from_npc_result).with('shaman', 103)
      expect(instance).not_to have_received(:get_water)
      expect(DRCT).not_to have_received(:walk_to)
    end

    it 'does not order when a primer is already carried' do
      allow(DRCI).to receive(:exists?).with('wolf primer').and_return(true)
      allow(DRCT).to receive(:order_from_npc_result)
      allow(DRCI).to receive(:inside?).and_return(true)
      allow(instance).to receive(:clean_altar)
      allow(DRC).to receive(:bput).and_return('You get')
      allow(instance).to receive(:waitfor)
      allow(DRC).to receive(:fix_standing)

      instance.use_altar

      expect(DRCT).not_to have_received(:order_from_npc_result)
    end
  end
end
