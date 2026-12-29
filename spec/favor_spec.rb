# frozen_string_literal: true

require 'ostruct'
require 'timeout'

require_relative 'spec_helper'

load_lic_class('favor.lic', 'CrossingFavor')

RSpec.describe CrossingFavor do
  include GameLineFeed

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
      water_source: { 'id' => 8183, 'noun' => 'fountain' },
      room: 1234,
      altar_noun: 'granite'
    }
    defaults.merge(overrides).each do |k, v|
      instance.instance_variable_set(:"@#{k}", v)
    end
    instance
  end

  let(:instance) { build_instance }

  # base-theurgy, cut down to what the altar lookups read, as get_data
  # gives it: an OpenStruct, whose select and keys are not a Hash's.
  let(:theurgy) do
    OpenStruct.new(
      'immortal_to_aspect' => { 'Kuniyo' => 'wolverine', 'Phelim' => 'raven' },
      'aspect_to_primer'   => { 'wolverine' => 205, 'raven' => 101 },
      'Shard'              => {
        'favor_altars' => {
          'Kuniyo' => { 'id' => 2888, 'adjective' => 'wood' },
          'Phelim' => { 'id' => 8128, 'adjective' => nil }
        },
        'primer_npc'   => 'theurgist',
        'holy_water'   => { 'id' => 8183, 'noun' => 'fountain' }
      },
      'Rossman\'s Landing' => { 'favor_altars' => { 'Hodierna' => { 'id' => 1, 'adjective' => 'oak' } } },
      # A YAML anchor entry, not a town (base-theurgy's "_P5 Shared").
      '_P5 Shared'         => { 'favor_altars' => { 'Kuniyo' => { 'id' => 9, 'adjective' => 'stone' } } },
      # An altar for an Immortal with no aspect (Riverhaven's Alduath).
      'Riverhaven'         => { 'favor_altars' => { 'Alduath' => { 'id' => 12_057, 'adjective' => 'yew' } }, 'primer_npc' => 'shaman' }
    )
  end

  before do
    allow(DRC).to receive(:message)
    allow(DRCI).to receive(:stow_hands)
    allow(instance).to receive(:pause)
    allow(instance).to receive(:running?).and_return(false)
    allow(instance).to receive(:get_data).with('theurgy').and_return(theurgy)
  end

  # ===========================================================================
  # #prepare_altar -- a town without the Immortal's altar stops with a
  # message instead of a NoMethodError
  # ===========================================================================
  describe '#prepare_altar' do
    it 'reads the room, adjective, aspect, primer and water source of an altar the town has' do
      instance = build_instance(hometown: 'Shard', settings: OpenStruct.new(water_holder: 'vial'))
      allow(instance).to receive(:get_data).with('theurgy').and_return(theurgy)

      instance.prepare_altar('Kuniyo')

      expect(instance.instance_variable_get(:@room)).to eq(2888)
      expect(instance.altar_name).to eq('wood altar')
      expect(instance.instance_variable_get(:@aspect)).to eq('wolverine')
      expect(instance.instance_variable_get(:@primer_number)).to eq(205)
      expect(instance.instance_variable_get(:@npc_name)).to eq('theurgist')
      expect(instance.instance_variable_get(:@water_holder)).to eq('vial')
    end

    it 'names an altar with no adjective in the data just "altar"' do
      instance = build_instance(hometown: 'Shard')
      allow(instance).to receive(:get_data).with('theurgy').and_return(theurgy)

      instance.prepare_altar('Phelim')

      expect(instance.altar_name).to eq('altar')
    end

    it 'stops with the Immortals the town has, and the towns with this one, when the town has no altar for it' do
      instance = build_instance(hometown: 'Rossman\'s Landing')
      allow(instance).to receive(:get_data).with('theurgy').and_return(theurgy)
      allow(instance).to receive(:running?).and_return(false)

      expect { instance.prepare_altar('Kuniyo') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Valid Immortals in Rossman\'s Landing: Hodierna')
      expect(DRC).to have_received(:message).with('Kuniyo has favor altars in: Shard. Set favor_town to one of them.')
    end

    it 'stops with a message, not a crash, for an altar whose Immortal has no aspect in the data' do
      instance = build_instance(hometown: 'Riverhaven')
      allow(instance).to receive(:get_data).with('theurgy').and_return(theurgy)

      expect { instance.prepare_altar('Alduath') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/no aspect or primer for Alduath/)
    end

    it 'stops with a message, not a crash, in a town with no altar data at all (Fang Cove)' do
      instance = build_instance(hometown: 'Fang Cove')
      allow(instance).to receive(:get_data).with('theurgy').and_return(theurgy)
      allow(instance).to receive(:running?).and_return(false)

      expect { instance.prepare_altar('Kuniyo') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Fang Cove has no favor altars.')
    end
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

    # The bank refused ("you do not seem to have an account with us") and
    # the run went on to the theurgist, who wanted 500 Dokoras the character
    # didn't have, every few minutes all morning (2026-12-28 log).
    it 'stops before walking to the seller when the coins could not be had' do
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)
      allow(DRCT).to receive(:order_from_npc_result)

      expect { instance.buy_primer }.to raise_error(SystemExit)
      expect(DRCT).not_to have_received(:order_from_npc_result)
      expect(DRC).to have_received(:message).with(/Could not get 250 coppers for a wolf primer/)
    end

    it 'asks for the coppers the primer number costs, in the favor town' do
      instance = build_instance(primer_number: 205, hometown: 'Shard')
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
      allow(DRCT).to receive(:order_from_npc_result).and_return(:bought)

      instance.buy_primer

      expect(DRCM).to have_received(:ensure_copper_on_hand).with(500, instance.instance_variable_get(:@settings), 'Shard')
    end

    it 'stops with a message, not a crash, in a town that has altars but no primer seller' do
      instance = build_instance(npc_name: nil, hometown: 'Rossman\'s Landing')
      allow(DRCT).to receive(:order_from_npc_result)

      expect { instance.buy_primer }.to raise_error(SystemExit)
      expect(DRCT).not_to have_received(:order_from_npc_result)
      expect(DRC).to have_received(:message).with(/Rossman's Landing has no primer seller/)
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
  # #get_water -- no water holder means stop, not a loop
  # ===========================================================================
  describe '#get_water' do
    it 'fills the water holder three times at the source (2026-12-28 log)' do
      allow(DRCT).to receive(:walk_to).and_return(true)
      sent = bput_replying('You fill your chalice with some water.')

      instance.get_water

      expect(DRCT).to have_received(:walk_to).with(8183)
      expect(sent).to eq(['fill chalice with water from fountain'] * 3)
    end

    it 'stops without filling when the water holder is not carried' do
      allow(DRCI).to receive(:get_item?).with('chalice').and_return(false)
      sent = bput_replying('You fill your chalice with some water.')

      expect { instance.get_water }.to raise_error(SystemExit)
      expect(sent).to be_empty
      expect(DRC).to have_received(:message).with(/Could not find your chalice \(water_holder\)/)
    end

    # Christus, 2025-09-14: every fill got this, then the run walked back to
    # the altar and round again.
    it 'stops when the fill names nothing' do
      sent = bput_replying('What were you referring to?')

      expect { instance.get_water }.to raise_error(SystemExit)
      expect(sent).to eq(['fill chalice with water from fountain'])
    end

    it 'stops when the walk to the source fails' do
      allow(DRCT).to receive(:walk_to).with(8183).and_return(false)
      allow(DRCI).to receive(:get_item?)

      expect { instance.get_water }.to raise_error(SystemExit)
      expect(DRCI).not_to have_received(:get_item?)
      expect(DRC).to have_received(:message).with('Could not walk to the holy water (room 8183), exiting.')
    end

    it 'stops with a message, not a crash, in a town without a holy water source' do
      instance = build_instance(water_source: nil)

      expect { instance.get_water }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/has no holy water source/)
    end
  end

  # ===========================================================================
  # #clean_altar -- bounded, and the water is fetched once
  # ===========================================================================
  describe '#clean_altar' do
    before { allow(instance).to receive(:get_water) }

    it 'is done at once when the altar is already clean (2026-09-11 log)' do
      sent = bput_replying('But the altar is perfectly clean!')

      instance.clean_altar

      expect(sent).to eq(['clean granite altar with water in chalice'])
    end

    it 'waits for the clean to finish after it starts (2026-12-28 log)' do
      bput_replying('You begin to wash a living wood altar with your holy water.')
      allow(instance).to receive(:pause) { Flags['favor-clean-done'] = true }

      expect { instance.clean_altar }.not_to raise_error
      expect(Flags['favor-clean-done']).to be_nil
    end

    it 'cleans again after a clean that does not work, and stops after the last try' do
      sent = bput_replying('You begin to wash a living wood altar with your holy water.')
      allow(instance).to receive(:pause) { Flags['favor-clean-failed'] = true }

      expect { Timeout.timeout(5) { instance.clean_altar } }.to raise_error(SystemExit)
      expect(sent.size).to eq(CrossingFavor::CLEAN_ATTEMPTS)
      expect(DRC).to have_received(:message).with(/still isn't clean after 4 tries/)
    end

    it 'stops after a clean that never ends, rather than waiting forever' do
      sent = bput_replying('You begin to wash a living wood altar with your holy water.')

      expect { Timeout.timeout(5) { instance.clean_altar } }.to raise_error(SystemExit)
      expect(sent.size).to eq(CrossingFavor::CLEAN_ATTEMPTS)
    end

    # Christus, 2025-09-14: 263 rounds of altar, fountain, altar in 8 hours.
    it 'fetches water once when the altar asks for it, then stops if it asks again' do
      sent = bput_replying('Wash the altar with what?')

      expect { Timeout.timeout(5) { instance.clean_altar } }.to raise_error(SystemExit)
      expect(instance).to have_received(:get_water).once
      expect(sent.size).to eq(2)
      expect(DRC).to have_received(:message).with(/still wants water after fetching more/)
    end

    it 'leaves no flags behind' do
      bput_replying('But the altar is perfectly clean!')

      instance.clean_altar

      expect(Flags['favor-clean-done']).to be_nil
      expect(Flags['favor-clean-failed']).to be_nil
    end
  end

  # ===========================================================================
  # #pray_for_orb -- bounded wait for the gods
  # ===========================================================================
  describe '#pray_for_orb' do
    before do
      allow(DRC).to receive(:fix_standing)
      bput_replying('You begin to pray, kneeling before the altar.  A sense of peace and tranquility fills you as you murmur softly.')
    end

    it 'returns once the offering is consumed (2026-12-28 log)' do
      allow(instance).to receive(:pause) do
        deliver('An overwhelming sense of contentment fills you as your offering is consumed in a blinding flash of light.  ' \
                'When your vision clears, a <a exist="131285072" noun="orb">glowing Kuniyo orb</a> rests in its place upon the ' \
                '<a exist="91165" noun="altar">altar</a>.')
      end

      expect { instance.pray_for_orb }.not_to raise_error
      expect(Flags['favor-offering']).to be_nil
    end

    it 'stands and stops when the gods never answer, rather than waiting forever' do
      expect { Timeout.timeout(5) { instance.pray_for_orb } }.to raise_error(SystemExit)
      expect(DRC).to have_received(:fix_standing)
      expect(DRC).to have_received(:message).with(/No orb appeared on the granite altar within 60 seconds/)
      expect(Flags['favor-offering']).to be_nil
    end
  end

  # ===========================================================================
  # #use_altar -- a failed primer purchase stops the run before the altar
  # ===========================================================================
  describe '#use_altar' do
    before do
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
      allow(instance).to receive(:get_water)
      allow(DRCT).to receive(:walk_to).and_return(true)
    end

    it 'buys a primer when none is carried' do
      allow(DRCI).to receive(:exists?).with('wolf primer').and_return(false)
      allow(DRCT).to receive(:order_from_npc_result).and_return(:no_coins)

      expect { instance.use_altar }.to raise_error(SystemExit)
      expect(DRCT).to have_received(:order_from_npc_result).with('shaman', 103)
      expect(instance).not_to have_received(:get_water)
      expect(DRCT).not_to have_received(:walk_to)
    end

    it 'does not order, or ask for coins, when a primer is already carried' do
      allow(DRCI).to receive(:exists?).with('wolf primer').and_return(true)
      allow(DRCT).to receive(:order_from_npc_result)
      allow(DRCI).to receive(:inside?).and_return(true)
      allow(instance).to receive(:clean_altar)
      allow(instance).to receive(:pray_for_orb)
      allow(DRC).to receive(:bput).and_return('You get')
      allow(DRC).to receive(:fix_standing)

      instance.use_altar

      expect(DRCT).not_to have_received(:order_from_npc_result)
      expect(DRCM).not_to have_received(:ensure_copper_on_hand)
    end

    it 'stops without a water holder setting before buying anything' do
      instance = build_instance(water_holder: nil)
      allow(DRCI).to receive(:exists?)

      expect { instance.use_altar }.to raise_error(SystemExit)
      expect(DRCI).not_to have_received(:exists?)
    end

    it 'stops when the walk to the altar fails' do
      allow(DRCI).to receive(:exists?).and_return(true)
      allow(DRCI).to receive(:inside?).and_return(true)
      allow(DRCT).to receive(:walk_to).with(1234).and_return(false)
      allow(instance).to receive(:clean_altar)

      expect { instance.use_altar }.to raise_error(SystemExit)
      expect(instance).not_to have_received(:clean_altar)
    end

    it 'stops when the primer is gone at the altar' do
      allow(DRCI).to receive(:exists?).and_return(true)
      allow(DRCI).to receive(:inside?).and_return(true)
      allow(instance).to receive(:clean_altar)
      allow(instance).to receive(:pray_for_orb)
      sent = bput_replying('What were you referring to?')

      expect { instance.use_altar }.to raise_error(SystemExit)
      expect(sent).to eq(['get my wolf primer'])
      expect(instance).not_to have_received(:pray_for_orb)
    end
  end

  # ===========================================================================
  # #use_puzzle -- missing settings or puzzle stop with a message
  # ===========================================================================
  describe '#use_puzzle' do
    let(:towns) { OpenStruct.new('Crossing' => { 'favor_puzzle' => { 'id' => 1420 } }, 'Fang Cove' => {}) }

    before { allow(instance).to receive(:get_data).with('town').and_return(towns) }

    it 'stops when favor_god is not set' do
      instance.instance_variable_set(:@hometown_data, towns['Crossing'])

      expect { instance.use_puzzle }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/Set favor_god/)
    end

    it 'stops with the towns that have a puzzle when the favor town has none' do
      instance = build_instance(settings: OpenStruct.new(favor_god: 'Hodierna'), hometown: 'Fang Cove', hometown_data: {})
      allow(instance).to receive(:get_data).with('town').and_return(towns)

      expect { instance.use_puzzle }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Fang Cove has no favor puzzle. Set favor_town to a town that has one (Crossing), exiting.')
    end

    it 'stops after PUZZLE_PRAYERS prayers that never reach the voice' do
      instance = build_instance(settings: OpenStruct.new(favor_god: 'Hodierna'), hometown_data: towns['Crossing'])
      allow(DRCT).to receive(:walk_to).and_return(true)
      sent = bput_replying('')

      expect { Timeout.timeout(5) { instance.use_puzzle } }.to raise_error(SystemExit)
      expect(sent).to eq(['pray'] * CrossingFavor::PUZZLE_PRAYERS)
    end
  end
end
