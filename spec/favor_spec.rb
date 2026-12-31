# frozen_string_literal: true

require 'ostruct'
require 'timeout'
require 'yaml'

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
      'neutral_immortals'  => ['Everild', 'Hodierna', 'Meraud', "Hav'roth"],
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
      # The GET replies (Rhodium 2026-08-06).
      bput_replying("You get a parchment wolverine primer from inside your traveler's pack.",
                    'You get a glowing Kuniyo orb from atop a living wood altar.')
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

    # #8660: a chat line with "You get" in it passed for the primer GET and
    # skipped this stop. Quilsilgas 2026-12-13 (2026-12-13_03-38-14.xml:7342).
    it 'still stops when the primer is gone and a chat line says "You get" first' do
      allow(DRCI).to receive(:exists?).and_return(true)
      allow(DRCI).to receive(:inside?).and_return(true)
      allow(instance).to receive(:clean_altar)
      allow(instance).to receive(:pray_for_orb)
      sent = bput_replying(%([DRPrime]-DR:Damiza: "Yeah!  You get 'em!"), 'What were you referring to?')

      expect { instance.use_altar }.to raise_error(SystemExit)
      expect(sent).to eq(['get my wolf primer'])
      expect(DRC).to have_received(:message).with('Somehow you lost your primer, exiting.')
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

  # ===========================================================================
  # favor check -- what checkfavors did, with its replies from real logs
  # ===========================================================================
  describe '#check_favors' do
    # Verbatim replies (Kurtus 2026-09-11/12, Alexzander 2023-12-11,
    # Abalachre 2026-12-28).
    let(:favors49) { 'You currently have 49 favors with the gods.' }
    let(:favors10) { 'You currently have 10 favors with the gods.' }
    let(:no_favors) { 'You are not currently favored by the gods!' }
    let(:tapped) { 'The orb is delicate.  Tapping it is not advised.' }
    let(:no_orb) { 'I could not find what you were referring to.' }
    let(:ready) do
      'The Kuniyo orb feels warm to your touch and has a strong, steady glow.  The strange tugging sensation is gone, ' \
        'leading you to believe that your sacrifice is properly prepared.'
    end
    let(:not_ready) do
      'As you rub the Kuniyo orb, it glows slightly more intensely and you feel a strange tugging, as if something has been ' \
        'moved from you to the orb.  You sense, though, that your sacrifice is not yet fully prepared.'
    end
    let(:lacking) do
      'You rub the Kuniyo orb and feel a strange tugging, but nothing really seems to happen.  You sense you are lacking in the ' \
        'type of sacrifice the orb requires.'
    end
    let(:unworthy) do
      'You sense that this Kuniyo orb is not deemed worthy to hold your required sacrifice.  Perhaps another would work at this time?'
    end

    let(:instance) { build_instance(settings: OpenStruct.new(favor_goal: 50, favor_god: 'Kuniyo'), hometown: 'Shard') }

    before do
      allow(instance).to receive(:get_orb)
      allow(instance).to receive(:place_orb)
    end

    it 'sends nothing when the experience window already shows the goal' do
      DRStats.favors = 50
      sent = bput_replying_to({})

      instance.check_favors

      expect(sent).to be_empty
    end

    it 'asks FAVOR when the experience window shows fewer (it reads 0 before its first update)' do
      DRStats.favors = 0
      sent = bput_replying_to('favor' => ['You currently have 50 favors with the gods.', 'Your most recent favor was granted by Kuniyo.'])

      instance.check_favors

      expect(sent).to eq(['favor'])
    end

    # Saelia 2026-04-15 and Alexzander 2026-07-17: FAVOR got no reply, the
    # count was read as 0 and the run went on as if there were no favors.
    it 'does nothing at all when FAVOR gets no reply' do
      sent = bput_replying_to({})

      expect { instance.check_favors }.to raise_error(SystemExit)
      expect(sent).to eq(['favor'])
      expect(instance).not_to have_received(:get_orb)
      expect(DRC).to have_received(:message).with(/favor count is unknown/)
    end

    it 'gets an orb when there are no favors and no orb (2026-12-28 log)' do
      sent = bput_replying_to('favor' => [no_favors], 'tap my Kuniyo orb' => [no_orb])

      instance.check_favors

      expect(sent).to eq(['favor', 'tap my Kuniyo orb'])
      expect(instance).to have_received(:get_orb)
    end

    it 'rubs the orb and leaves it while it still wants sacrifice' do
      sent = bput_replying_to('favor' => [favors10], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [not_ready])

      instance.check_favors

      expect(sent).to eq(['favor', 'tap my Kuniyo orb', 'rub my Kuniyo orb'])
      expect(instance).not_to have_received(:place_orb)
      expect(instance).not_to have_received(:get_orb)
    end

    it 'leaves the orb when the character lacks the sacrifice it wants' do
      bput_replying_to('favor' => [favors10], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [lacking])

      instance.check_favors

      expect(instance).not_to have_received(:place_orb)
      expect(instance).not_to have_received(:get_orb)
    end

    it 'places a full orb and gets the next one while more favors are wanted' do
      bput_replying_to('favor' => [favors10], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [ready])

      instance.check_favors

      expect(instance).to have_received(:place_orb).ordered
      expect(instance).to have_received(:get_orb).ordered
    end

    it 'places the full orb that makes the goal and gets no other' do
      bput_replying_to('favor' => [favors49], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [ready])

      instance.check_favors

      expect(instance).to have_received(:place_orb)
      expect(instance).not_to have_received(:get_orb)
    end

    # Alexzander 2023-12-11: the reply matched nothing, the bput waited 15
    # seconds every run, and the orb was never replaced.
    it 'gets a new orb in place of an unworthy one, and says to get rid of the old one' do
      bput_replying_to('favor' => [favors10], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [unworthy])
      allow(instance).to receive(:get_orb) do
        UserVars.favor_orb_id = '131285072'
        UserVars.favor_orb_god = 'Kuniyo'
      end

      instance.check_favors

      expect(instance).to have_received(:get_orb)
      expect(instance).not_to have_received(:place_orb)
      expect(DRC).to have_received(:message).with(/not deemed worthy to hold your sacrifice.*get rid of the old orb yourself/)
    end

    it 'stops when the new orb could not be told from the unworthy one, so no run buys another' do
      bput_replying_to('favor' => [favors10], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [unworthy])

      expect { instance.check_favors }.to raise_error(SystemExit)
      expect(instance).to have_received(:get_orb).once
      expect(DRC).to have_received(:message).with(/Could not tell the new Kuniyo orb from the unworthy one/)
    end

    # mrhoribu on #8593: ids change at each login, so the unworthy orb can be
    # found by name again; and a character whose every orb is unworthy would
    # buy one per run.
    it 'does not buy a second orb for an unworthy one, and stops with the message' do
      UserVars.favor_unworthy_replaced = true
      bput_replying_to('favor' => [favors10], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [unworthy])

      expect { instance.check_favors }.to raise_error(SystemExit)
      expect(instance).not_to have_received(:get_orb)
      expect(DRC).to have_received(:message).with(/has already got a new orb in place of an unworthy one\. Get rid of the unworthy orb/)
    end

    # mrhoribu, round 2 on #8593: the flag was set before get_orb, so a run
    # that stopped before getting an orb used up the replacement.
    it 'leaves the replacement for the next run when it stops before it gets an orb' do
      bput_replying_to('favor' => [favors10], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [unworthy])
      allow(instance).to receive(:get_orb) { instance.give_up('Could not get 500 coppers for a wolverine primer, neither on hand nor from the Shard bank, exiting.') }

      expect { instance.check_favors }.to raise_error(SystemExit)
      expect(UserVars.favor_unworthy_replaced).to be_nil

      # The stop started the hour's wait; the next try comes after it.
      later = Time.now + CrossingFavor::RETRY_SECONDS + 1
      allow(Time).to receive(:now).and_return(later)
      allow(instance).to receive(:get_orb) do
        $right_hand = 'glowing Kuniyo orb'
        $hand_ids = { 'glowing Kuniyo orb' => '131300000' }
        instance.remember_orb
      end

      instance.check_favors

      expect(instance).to have_received(:get_orb).twice
      expect(UserVars.favor_unworthy_replaced).to be(true)
    end

    it 'counts the replacement as used once an orb is taken, even if the run stops after that (the puzzle)' do
      bput_replying_to('favor' => [favors10], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [unworthy])
      allow(instance).to receive(:get_orb) do
        $right_hand = 'glowing Kuniyo orb'
        $hand_ids = { 'glowing Kuniyo orb' => '131300000' }
        instance.remember_orb
        instance.give_up("The puzzle's window still isn't open after 10 tries, exiting.")
      end

      expect { instance.check_favors }.to raise_error(SystemExit)
      expect(UserVars.favor_unworthy_replaced).to be(true)
    end

    it 'after a relogin (the remembered id is gone) finds the unworthy orb by name and still buys no second orb' do
      UserVars.favor_unworthy_replaced = true
      UserVars.favor_orb_id = '131300000'
      UserVars.favor_orb_god = 'Kuniyo'
      sent = bput_replying_to('favor' => [favors10], 'tap #131300000' => [no_orb], 'tap my Kuniyo orb' => [tapped],
                              'rub my Kuniyo orb' => [unworthy])

      expect { instance.check_favors }.to raise_error(SystemExit)
      expect(sent).to eq(['favor', 'tap #131300000', 'tap my Kuniyo orb', 'rub my Kuniyo orb'])
      expect(instance).not_to have_received(:get_orb)
    end

    context 'with the orb favor took remembered by id' do
      before do
        UserVars.favor_orb_id = '131285072'
        UserVars.favor_orb_god = 'Kuniyo'
      end

      it "leaves another Immortal's remembered orb alone and looks by name" do
        UserVars.favor_orb_god = 'Meraud'
        sent = bput_replying_to('favor' => [favors10], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [not_ready])

        instance.check_favors

        expect(sent).to eq(['favor', 'tap my Kuniyo orb', 'rub my Kuniyo orb'])
        expect(UserVars.favor_orb_id).to eq('131285072')
      end

      it 'taps and rubs that orb by id' do
        sent = bput_replying_to('favor' => [favors10], 'tap #131285072' => [tapped], 'rub #131285072' => [not_ready])

        instance.check_favors

        expect(sent).to eq(['favor', 'tap #131285072', 'rub #131285072'])
      end

      it 'forgets an orb that is gone and looks for one by name' do
        sent = bput_replying_to('favor' => [favors10], 'tap #131285072' => [no_orb], 'tap my Kuniyo orb' => [tapped],
                                'rub my Kuniyo orb' => [not_ready])

        instance.check_favors

        expect(sent).to eq(['favor', 'tap #131285072', 'tap my Kuniyo orb', 'rub my Kuniyo orb'])
        expect(UserVars.favor_orb_id).to be_nil
      end

      it 'looks by name when TAP by id says "What were you referring to?", even after a quoted TAP line' do
        sent = bput_replying_to('favor' => [favors10], 'tap #131285072' => ['Someone says, "The orb is delicate."', 'What were you referring to?'],
                                'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [not_ready])

        instance.check_favors

        expect(sent).to eq(['favor', 'tap #131285072', 'tap my Kuniyo orb', 'rub my Kuniyo orb'])
        expect(UserVars.favor_orb_id).to be_nil
      end

      it 'keeps the remembered orb when a player quotes a missing-item line before the TAP reply' do
        sent = bput_replying_to('favor' => [favors10], 'tap #131285072' => ['Someone says, "What were you referring to?"', tapped],
                                'rub #131285072' => [not_ready])

        instance.check_favors

        expect(sent).to eq(['favor', 'tap #131285072', 'rub #131285072'])
        expect(UserVars.favor_orb_id).to eq('131285072')
      end

      it 'names the unworthy orb by id when it says to get rid of it' do
        bput_replying_to('favor' => [favors10], 'tap #131285072' => [tapped], 'rub #131285072' => [unworthy])
        allow(instance).to receive(:get_orb) do
          UserVars.favor_orb_id = '131300000'
          UserVars.favor_orb_god = 'Kuniyo'
        end

        instance.check_favors

        expect(DRC).to have_received(:message).with(/Kuniyo orb \(#131285072\) is not deemed worthy/)
        expect(UserVars.favor_orb_id).to eq('131300000')
      end
    end

    # OSXLich-Doug's replay on #8589: a player's line quoting a reply came just
    # before the game's own, and the quote decided the TAP. Only the game's
    # line may decide it.
    context 'when a player quotes a reply just before the game sends its own' do
      # Efrate on the General channel, 2023-11-15 (verbatim).
      let(:quoted_unworthy) do
        '[General][Efrate] "Question for clerics, any reason why my orb I got for favors from is "not deemed worthy to hold ' \
          'your required sacrifice?  Prehaps another would work at this time?"  only 11 favors, and the 2 I did before worked fine"'
      end

      it 'rubs and places the carried orb instead of getting another' do
        bput_replying_to('favor' => [favors49], 'tap my Kuniyo orb' => ['Someone says, "What were you referring to?"', tapped],
                         'rub my Kuniyo orb' => [ready])

        instance.check_favors

        expect(instance).to have_received(:place_orb)
        expect(instance).not_to have_received(:get_orb)
      end

      it 'still gets an orb when the game then says there is none' do
        bput_replying_to('favor' => [no_favors], 'tap my Kuniyo orb' => ['Someone whispers, "The orb is delicate."', no_orb])

        instance.check_favors

        expect(instance).to have_received(:get_orb)
      end

      it 'reads the rub from the game, not from a quoted unworthy line' do
        sent = bput_replying_to('favor' => [favors10], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [quoted_unworthy, not_ready])

        instance.check_favors

        expect(sent).to eq(['favor', 'tap my Kuniyo orb', 'rub my Kuniyo orb'])
        expect(instance).not_to have_received(:get_orb)
        expect(instance).not_to have_received(:place_orb)
        expect(DRC).not_to have_received(:message).with(/not deemed worthy/)
      end
    end

    it 'gets an orb when TAP says "What were you referring to?"' do
      bput_replying_to('favor' => [no_favors], 'tap my Kuniyo orb' => ['What were you referring to?'])

      instance.check_favors

      expect(instance).to have_received(:get_orb)
    end

    it 'tries again next time when the orb gets no reply' do
      bput_replying_to('favor' => [favors10])

      instance.check_favors

      expect(instance).not_to have_received(:get_orb)
      expect(DRC).to have_received(:message).with(/No reply about your Kuniyo orb/)
    end

    # OSXLich-Doug on #8589: profiles/Samples/Bard/Karaleigh-setup.yaml sets
    # favor_goal: .inf, which to_i can't convert.
    it 'keeps going with no limit for favor_goal: .inf, as loaded from the sample profile' do
      goal = YAML.unsafe_load_file(File.expand_path('../profiles/Samples/Bard/Karaleigh-setup.yaml', __dir__))['favor_goal']
      instance = build_instance(settings: OpenStruct.new(favor_goal: goal, favor_god: 'Meraud'))
      allow(instance).to receive(:get_orb)
      allow(instance).to receive(:place_orb)
      DRStats.favors = 5000
      # Verbatim Meraud rub reply (2022-06-28 to 2026-08-27 logs).
      sent = bput_replying_to('favor' => ['You currently have 20 favors with the gods.'], 'tap my Meraud orb' => ['The orb is delicate.  Tapping it is not advised.'],
                              'rub my Meraud orb' => ['As you rub the Meraud orb, it glows slightly more intensely and you feel a strange tugging, as if ' \
                                                      'something has been moved from you to the orb.  You sense, though, that your sacrifice is not yet fully prepared.'])

      instance.check_favors

      expect(goal).to eq(Float::INFINITY)
      expect(sent).to eq(['favor', 'tap my Meraud orb', 'rub my Meraud orb'])
    end

    it 'with favor_goal: .inf, gets the next orb after placing a full one' do
      instance = build_instance(settings: OpenStruct.new(favor_goal: Float::INFINITY, favor_god: 'Kuniyo'))
      allow(instance).to receive(:get_orb)
      allow(instance).to receive(:place_orb)
      bput_replying_to('favor' => [favors49], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [ready])

      instance.check_favors

      expect(instance).to have_received(:place_orb).ordered
      expect(instance).to have_received(:get_orb).ordered
    end

    it 'says nothing and sends nothing with favor_goal: 0, which turns favors off (validate.lic)' do
      instance = build_instance(settings: OpenStruct.new(favor_goal: 0, favor_god: 'Kuniyo'))
      sent = bput_replying_to({})

      instance.check_favors

      expect(sent).to be_empty
      expect(DRC).not_to have_received(:message)
    end

    it 'says favor_goal is missing instead of doing nothing silently' do
      instance = build_instance(settings: OpenStruct.new(favor_god: 'Kuniyo'))
      sent = bput_replying_to({})

      instance.check_favors

      expect(sent).to be_empty
      expect(DRC).to have_received(:message).with(/favor_goal is not set/)
    end

    it 'uses the favor saver instead of an orb when one is set' do
      instance = build_instance(settings: OpenStruct.new(favor_goal: 50, favor_god: 'Kuniyo', favor_saver: 'uthamar orb'))
      allow(instance).to receive(:use_favor_saver)
      sent = bput_replying_to('favor' => [favors10])

      instance.check_favors

      expect(instance).to have_received(:use_favor_saver)
      expect(sent).to eq(['favor'])
    end
  end

  describe '#place_orb' do
    let(:instance) do
      build_instance(settings: OpenStruct.new(favor_god: 'Kuniyo'), hometown: 'Shard', hometown_data: { 'favor_altar' => { 'id' => 11_381 } })
    end

    before { allow(DRCT).to receive(:walk_to).and_return(true) }

    it 'walks to the favor altar and puts the orb on it (Kurtus 2026-09-12)' do
      sent = bput_replying('As you start to place your Kuniyo orb on the altar it leaps from your hand and suddenly glows brightly, ' \
                           'hovering just above the altar before it bursts into a flash of excruciatingly beautiful light')

      allow(DRCI).to receive(:get_item?).and_return(true)

      instance.place_orb

      expect(DRCT).to have_received(:walk_to).with(11_381)
      expect(DRCI).to have_received(:get_item?).with('Kuniyo orb')
      expect(sent).to eq(['put my Kuniyo orb on altar'])
    end

    it 'stops without a put when the orb cannot be got out' do
      allow(DRCI).to receive(:get_item?).and_return(false)
      sent = bput_replying('As you start to place your Kuniyo orb on the altar it leaps from your hand')

      expect { instance.place_orb }.to raise_error(SystemExit)
      expect(sent).to be_empty
    end

    it 'empties the hands before it walks to the altar for the orb' do
      allow(DRCI).to receive(:get_item?).and_return(true)
      emptied = []
      allow_any_instance_of(EquipmentManager).to receive(:empty_hands) { emptied << :empty_hands }
      allow(DRCT).to receive(:walk_to) do
        emptied << :walk
        true
      end
      bput_replying('As you start to place your Kuniyo orb on the altar it leaps from your hand')

      instance.place_orb

      expect(emptied).to eq(%i[empty_hands walk])
    end

    it 'gets and puts the remembered orb by id, then forgets it' do
      UserVars.favor_orb_id = '131285072'
      UserVars.favor_orb_god = 'Kuniyo'
      $hand_ids = { 'glowing Kuniyo orb' => '131285072' }
      allow(DRCI).to receive(:get_item?).with('#131285072') { $right_hand = 'glowing Kuniyo orb' }
      sent = bput_replying('As you start to place your Kuniyo orb on the altar it leaps from your hand')

      instance.place_orb

      expect(sent).to eq(['put #131285072 on altar'])
      expect([UserVars.favor_orb_id, UserVars.favor_orb_god]).to eq([nil, nil])
    end

    it 'allows the next unworthy replacement once an orb has been placed' do
      UserVars.favor_unworthy_replaced = true
      allow(DRCI).to receive(:get_item?).and_return(true)
      bput_replying('As you start to place your Kuniyo orb on the altar it leaps from your hand')

      instance.place_orb

      expect(UserVars.favor_unworthy_replaced).to be_nil
    end

    it 'keeps the remembered orb when the altar does not take it' do
      UserVars.favor_orb_id = '131285072'
      UserVars.favor_orb_god = 'Kuniyo'
      allow(DRCI).to receive(:get_item?).and_return(true)
      bput_replying('What were you referring to?')

      expect { instance.place_orb }.to raise_error(SystemExit)
      expect(UserVars.favor_orb_id).to eq('131285072')
    end

    it 'stows the orb and stops when the altar does not take it' do
      bput_replying('What were you referring to?')

      expect { instance.place_orb }.to raise_error(SystemExit)
      expect(DRCI).to have_received(:stow_hands)
    end

    # OSXLich-Doug's replay on #8589: a quoted placement line came before a
    # real refusal and passed for the altar taking the orb.
    it 'stops when the altar refuses, even after a player quotes the placement line' do
      bput_replying('Someone whispers, "As you start to place your Kuniyo orb on the altar it leaps from your hand"', 'What were you referring to?')

      expect { instance.place_orb }.to raise_error(SystemExit)
      expect(DRCI).to have_received(:stow_hands)
    end

    it 'stops before walking when the town has no favor altar' do
      instance = build_instance(settings: OpenStruct.new(favor_god: 'Kuniyo'), hometown: 'Fang Cove', hometown_data: {})

      expect { instance.place_orb }.to raise_error(SystemExit)
      expect(DRCT).not_to have_received(:walk_to)
      expect(DRC).to have_received(:message).with(/Fang Cove has no favor altar/)
    end
  end

  describe '#use_favor_saver' do
    let(:instance) do
      build_instance(settings: OpenStruct.new(favor_saver: 'uthamar orb'), hometown: 'Shard', hometown_data: { 'favor_altar' => { 'id' => 11_381 } })
    end

    before do
      $worn_items = [OpenStruct.new(name: 'uthamar orb', noun: 'orb', id: '5551')]
      $hand_ids = { 'uthamar orb' => '5551' }
      allow(DRCT).to receive(:walk_to).and_return(true)
      allow(DRCI).to receive(:remove_item?) { $right_hand = 'uthamar orb' }
      allow(DRCI).to receive(:wear_item?)
    end

    # The logs hold no favor saver replies (no character uses one), so the
    # replies here are the script's own pattern fragments, not game lines;
    # the example checks only how the saver is named.
    it 'looks at the worn saver, and puts and raises it, by id' do
      sent = []
      allow(DRC).to receive(:bput) do |command, *_patterns|
        sent << command
        command.start_with?('look') ? 'strong and steady' : ''
      end

      instance.use_favor_saver

      expect(sent).to eq(['look #5551', 'put #5551 on altar', 'raise #5551'])
      expect(DRCT).to have_received(:walk_to).with(11_381)
    end
  end

  describe '#get_orb' do
    before do
      allow(instance).to receive(:use_altar)
      allow(instance).to receive(:use_puzzle)
      allow(instance).to receive(:prepare_altar)
    end

    it "uses favor_god's altar with use_favor_altars" do
      instance.instance_variable_set(:@settings, OpenStruct.new(use_favor_altars: true, favor_god: 'kuniyo'))

      instance.get_orb

      expect(instance).to have_received(:prepare_altar).with('Kuniyo')
      expect(instance).to have_received(:use_altar)
      expect(instance).not_to have_received(:use_puzzle)
    end

    it 'uses the puzzle without use_favor_altars, and stows the orb after it' do
      instance.instance_variable_set(:@settings, OpenStruct.new(favor_god: 'Hodierna'))

      instance.get_orb

      expect(instance).to have_received(:use_puzzle).ordered
      expect(DRCI).to have_received(:stow_hands).ordered
      expect(instance).not_to have_received(:use_altar)
    end

    it 'stops when use_favor_altars has no favor_god to use' do
      instance.instance_variable_set(:@settings, OpenStruct.new(use_favor_altars: true))

      expect { instance.get_orb }.to raise_error(SystemExit)
      expect(instance).not_to have_received(:use_altar)
    end
  end

  # ===========================================================================
  # The orb run by id: primer, water holder and orb (ids from a 2026-12-28 log)
  # ===========================================================================
  describe 'the altar run by id' do
    let(:primer_name) { 'parchment wolverine primer' }
    # The GET replies (Rhodium 2026-08-06).
    let(:primer_got) { "You get a parchment wolverine primer from inside your traveler's pack." }
    let(:orb_got) { 'You get a glowing Kuniyo orb from atop a living wood altar.' }
    let(:instance) do
      build_instance(aspect: 'wolverine', primer_number: 205, npc_name: 'theurgist', altar_noun: 'wood', room: 2888, hometown: 'Shard')
    end

    before do
      $hand_ids = { primer_name => '131205693', 'chalice' => '131281988', 'glowing Kuniyo orb' => '131285072' }
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
      allow(DRCT).to receive(:walk_to).and_return(true)
      allow(DRC).to receive(:fix_standing)
      allow(instance).to receive(:clean_altar)
      allow(instance).to receive(:pray_for_orb)
      allow(DRCI).to receive(:stow_hands) do
        $right_hand = nil
        $left_hand = nil
      end
    end

    it 'keeps the id of the primer it buys' do
      allow(DRCT).to receive(:order_from_npc_result) do
        $right_hand = primer_name
        :bought
      end

      instance.buy_primer

      expect(instance.primer_ref).to eq('#131205693')
    end

    it 'names the bought primer, the water holder and nothing else by name at the altar, and remembers the orb' do
      allow(DRCI).to receive(:exists?).and_return(false)
      allow(DRCI).to receive(:inside?).and_return(true)
      allow(DRCT).to receive(:order_from_npc_result) do
        $right_hand = primer_name
        :bought
      end
      allow(DRCI).to receive(:get_item?).with('chalice') { $left_hand = 'chalice' }
      sent = []
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        case command
        when 'get #131205693'
          $right_hand = primer_name
          game_reply([primer_got], patterns)
        when 'put #131205693 on wood altar'
          $right_hand = nil
          'You reverently'
        when 'get orb from wood altar'
          $right_hand = 'glowing Kuniyo orb'
          game_reply([orb_got], patterns)
        else ''
        end
      end

      instance.instance_variable_set(:@immortal, 'Kuniyo')

      instance.use_altar

      expect(sent).to eq(['get #131205693', 'put #131205693 on wood altar', 'get orb from wood altar'])
      expect(instance.holder_ref).to eq('#131281988')
      expect(UserVars.favor_orb_id).to eq('131285072')
      expect(UserVars.favor_orb_god).to eq('Kuniyo')
    end

    it 'gets a primer it already carried by name, then puts it by the id in hand' do
      allow(DRCI).to receive(:exists?).and_return(true)
      allow(DRCI).to receive(:inside?).and_return(true)
      allow(DRCI).to receive(:get_item?).and_return(true)
      sent = []
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        $right_hand = primer_name if command == 'get my wolverine primer'
        command.start_with?('get') ? game_reply([primer_got, orb_got], patterns) : 'You reverently'
      end

      instance.use_altar

      expect(sent.first(2)).to eq(['get my wolverine primer', 'put #131205693 on wood altar'])
    end

    # OSXLich-Doug's replay on #8592: the failed GET returned control with
    # the character still kneeling from the prayer.
    ['What were you referring to?', 'I could not find what you were referring to.', nil].each do |reply|
      it "stands, stows and stops, and remembers no orb, when the GET gets #{reply ? reply.inspect : 'no reply'}" do
        allow(DRCI).to receive(:exists?).and_return(true)
        allow(DRCI).to receive(:inside?).and_return(true)
        allow(DRCI).to receive(:get_item?).and_return(true)
        UserVars.favor_orb_id = '999'
        order = []
        allow(DRC).to receive(:fix_standing) { order << :stand }
        allow(DRCI).to receive(:stow_hands) { order << :stow }
        allow(DRC).to receive(:message) { |message| order << message }
        allow(DRC).to receive(:bput) do |command, *patterns|
          command == 'get orb from wood altar' ? game_reply([reply].compact, patterns) : game_reply([primer_got], patterns)
        end

        expect { instance.use_altar }.to raise_error(SystemExit)
        expect(UserVars.favor_orb_id).to eq('999')
        expect(order.last(3)).to eq([:stand, :stow, 'No orb to take from the wood altar, exiting.'])
      end
    end

    # #8660: chat with "You get" in it decided the orb GET. Chat lines:
    # Quilsilgas 2026-12-13 (2026-12-13_03-38-14.xml:7342), Kythkani
    # 2026-12-11 (2026-12-11_02-59-37.xml:859). The GET's reply: Rhodium
    # 2026-08-06.
    context 'when a chat line with "You get" in it comes before the GET reply' do
      before do
        allow(DRCI).to receive(:exists?).and_return(true)
        allow(DRCI).to receive(:inside?).and_return(true)
        allow(DRCI).to receive(:get_item?).and_return(true)
        UserVars.favor_orb_id = '999'
      end

      it 'stops with no orb when only the chat came' do
        allow(DRC).to receive(:bput) do |command, *patterns|
          lines = command == 'get orb from wood altar' ? [%([DRPrime]-DR:Damiza: "Yeah!  You get 'em!")] : [primer_got]
          game_reply(lines, patterns)
        end

        expect { instance.use_altar }.to raise_error(SystemExit)
        expect(UserVars.favor_orb_id).to eq('999')
        expect(DRC).to have_received(:message).with('No orb to take from the wood altar, exiting.')
      end

      it 'takes and remembers the orb the GET reply gives, not stopping on the chat' do
        allow(DRC).to receive(:bput) do |command, *patterns|
          next game_reply([primer_got], patterns) unless command == 'get orb from wood altar'

          $right_hand = 'glowing Kuniyo orb'
          game_reply(['[General][Tolfit] "how do you get hair?"', orb_got], patterns)
        end

        instance.use_altar

        expect(UserVars.favor_orb_id).to eq('131285072')
        expect(DRC).not_to have_received(:message)
      end
    end

    it 'fills the water holder by the id it has in hand' do
      allow(DRCI).to receive(:get_item?).with('chalice') { $right_hand = 'chalice' }
      sent = bput_replying('You fill your chalice with some water.')

      instance.get_water

      expect(sent).to eq(['fill #131281988 with water from fountain'] * 3)
    end

    it "remembers a puzzle orb as favor_god's" do
      instance.instance_variable_set(:@settings, OpenStruct.new(favor_god: 'hodierna'))
      $right_hand = 'glowing Hodierna orb'
      $hand_ids = { 'glowing Hodierna orb' => '4242' }

      instance.remember_orb

      expect([UserVars.favor_orb_id, UserVars.favor_orb_god]).to eq(%w[4242 Hodierna])
    end

    it 'uses a worn water holder by its worn id when it will not come into hand' do
      instance = build_instance(water_holder: 'waterskin')
      $worn_items = [OpenStruct.new(name: 'leather waterskin', noun: 'waterskin', id: '777')]
      allow(DRCI).to receive(:get_item?).with('waterskin').and_return(false)
      allow(DRCI).to receive(:wearing?).with('waterskin').and_return(true)
      sent = bput_replying('You fill your waterskin with some water.')

      instance.get_water

      expect(sent).to eq(['fill #777 with water from fountain'] * 3)
    end

    it 'still stops when the water holder is neither got nor worn' do
      allow(DRCI).to receive(:get_item?).and_return(false)
      allow(DRCI).to receive(:wearing?).and_return(false)

      expect { instance.get_water }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/Could not find your chalice \(water_holder\)/)
    end

    # OSXLich-Doug on #8592: an explicit miss on the puzzle's orb GET went
    # on to GO ARCH.
    context 'when the puzzle voice accepts the god' do
      let(:instance) { build_instance(settings: OpenStruct.new(favor_god: 'Hodierna')) }

      before { allow(DRC).to receive(:fix_standing) }

      it 'stops before the arch when the orb is not there to take' do
        sent = bput_replying_to('say Hodierna' => ['rise and seek your favor'], 'get Hodierna orb from altar' => ['What were you referring to?'])

        expect { instance.enter_puzzle }.to raise_error(SystemExit)
        expect(sent).to eq(['say Hodierna', 'get Hodierna orb from altar'])
        expect(DRC).to have_received(:message).with('No Hodierna orb to take from the puzzle altar, exiting.')
      end

      it 'goes on into the puzzle when the GET gets a reply it does not know' do
        allow(instance).to receive(:do_puzzle)
        sent = bput_replying_to('say Hodierna' => ['rise and seek your favor'])

        instance.enter_puzzle

        expect(sent).to eq(['say Hodierna', 'get Hodierna orb from altar', 'go arch'])
        expect(instance).to have_received(:do_puzzle)
      end

      # #8660. Quilsilgas 2026-12-13 (2026-12-13_03-38-14.xml:7342).
      it 'does not take a chat line with "You get" in it for the orb' do
        allow(instance).to receive(:do_puzzle)
        allow(instance).to receive(:remember_orb)
        bput_replying_to('say Hodierna'                => ['rise and seek your favor'],
                         'get Hodierna orb from altar' => [%([DRPrime]-DR:Damiza: "Yeah!  You get 'em!")])

        instance.enter_puzzle

        expect(instance).not_to have_received(:remember_orb)
      end
    end

    it 'does not forget the remembered orb when the hands show no orb id' do
      UserVars.favor_orb_id = '131285072'

      instance.remember_orb

      expect(UserVars.favor_orb_id).to eq('131285072')
    end
  end

  # ===========================================================================
  # favor check holds off its walks for an hour after a run that had to stop
  # ===========================================================================
  describe 'the hold-off after a failed run' do
    let(:instance) { build_instance(settings: OpenStruct.new(favor_goal: 50, favor_god: 'Kuniyo'), hometown: 'Shard') }
    let(:no_orb) { 'I could not find what you were referring to.' }
    let(:not_ready) do
      'As you rub the Kuniyo orb, it glows slightly more intensely and you feel a strange tugging, as if something has been ' \
        'moved from you to the orb.  You sense, though, that your sacrifice is not yet fully prepared.'
    end
    let(:now) { Time.at(1_798_400_000) }

    before { allow(Time).to receive(:now).and_return(now) }

    # 2026-12-28: no coins, so the run stopped at the primer seller, every
    # few minutes all morning.
    it 'stops trying to get an orb for an hour after the run stopped while getting one' do
      bput_replying_to('favor' => ['You are not currently favored by the gods!'], 'tap my Kuniyo orb' => [no_orb])
      allow(instance).to receive(:get_orb) { instance.give_up('Could not get 500 coppers for a wolverine primer, neither on hand nor from the Shard bank, exiting.') }

      expect { instance.check_favors }.to raise_error(SystemExit)
      expect(UserVars.favor_retry_after).to eq(now.to_i + 3600)
      expect(UserVars.favor_retry_reason).to eq('Could not get 500 coppers for a wolverine primer, neither on hand nor from the Shard bank.')

      instance.check_favors

      expect(instance).to have_received(:get_orb).once
      expect(DRC).to have_received(:message).with(/favor check is waiting until \d\d:\d\d after: Could not get 500 coppers/)
    end

    it 'still rubs the orb while it waits, and says nothing about the wait then' do
      UserVars.favor_retry_after = now.to_i + 600
      allow(instance).to receive(:get_orb)
      sent = bput_replying_to('favor' => ['You currently have 10 favors with the gods.'], 'tap my Kuniyo orb' => ['The orb is delicate.  Tapping it is not advised.'],
                              'rub my Kuniyo orb' => [not_ready])

      instance.check_favors

      expect(sent).to eq(['favor', 'tap my Kuniyo orb', 'rub my Kuniyo orb'])
      expect(DRC).not_to have_received(:message).with(/waiting until/)
    end

    it 'tries again once the hour is over, and clears the wait when it gets the orb' do
      UserVars.favor_retry_after = now.to_i - 1
      UserVars.favor_retry_reason = 'old'
      bput_replying_to('favor' => ['You are not currently favored by the gods!'], 'tap my Kuniyo orb' => [no_orb])
      allow(instance).to receive(:get_orb)

      instance.check_favors

      expect(instance).to have_received(:get_orb)
      expect(UserVars.favor_retry_after).to be_nil
      expect(UserVars.favor_retry_reason).to be_nil
    end

    it 'does not hold off when only the FAVOR reply was missing' do
      bput_replying_to({})

      expect { instance.check_favors }.to raise_error(SystemExit)
      expect(UserVars.favor_retry_after).to be_nil
    end

    it 'holds off after a primer seller that could not be found, not just after give_up messages' do
      instance.instance_variable_set(:@retry_on_failure, true)
      allow(DRCT).to receive(:order_from_npc_result).and_return(:not_found)

      expect { instance.buy_primer }.to raise_error(SystemExit)
      expect(UserVars.favor_retry_after).to eq(now.to_i + 3600)
      expect(UserVars.favor_retry_reason).to eq('Could not find the shaman to buy a wolf primer.')
    end

    it 'holds off after the puzzle refuses a god that is not neutral' do
      instance = build_instance(settings: OpenStruct.new(favor_god: 'Kuniyo'), hometown_data: { 'favor_puzzle' => { 'id' => 1420 } })
      instance.instance_variable_set(:@retry_on_failure, true)
      allow(DRCT).to receive(:walk_to).and_return(true)
      allow(DRC).to receive(:bput) do |command, *_patterns|
        command == 'pray' ? 'if you have come seeking the favor of your god, declare that name now' : 'The voice speaks to you again saying, "You have indicated an unknown god with the name'
      end

      expect { instance.use_puzzle }.to raise_error(SystemExit)
      expect(DRCT).to have_received(:walk_to).with(1420)
      expect(UserVars.favor_retry_after).to eq(now.to_i + 3600)
    end

    it 'holds off after a town with no altar for favor_god, rather than pausing every run' do
      instance = build_instance(hometown: 'Fang Cove')
      instance.instance_variable_set(:@retry_on_failure, true)
      allow(instance).to receive(:get_data).with('theurgy').and_return(theurgy)
      allow(instance).to receive(:running?).and_return(false)

      expect { instance.prepare_altar('Kuniyo') }.to raise_error(SystemExit)
      expect(UserVars.favor_retry_after).to eq(now.to_i + 3600)
      expect(UserVars.favor_retry_reason).to eq('No usable Kuniyo altar in Fang Cove.')
    end

    context 'when the stop came while placing a full orb' do
      before do
        UserVars.favor_orb_id = '131285072'
        UserVars.favor_orb_god = 'Kuniyo'
        bput_replying_to('favor'          => ['You currently have 10 favors with the gods.'],
                         'tap #131285072' => ['The orb is delicate.  Tapping it is not advised.'],
                         'rub #131285072' => ['The Kuniyo orb feels warm to your touch and has a strong, steady glow.  The strange tugging ' \
                                              'sensation is gone, leading you to believe that your sacrifice is properly prepared.'])
        allow(instance).to receive(:place_orb) { instance.give_up('Could not walk to the favor altar (room 11381), exiting.') }
        allow(instance).to receive(:get_orb)
      end

      it 'says that favor places the orb now' do
        expect { instance.check_favors }.to raise_error(SystemExit)
        expect(UserVars.favor_retry_stage).to eq('place')
        expect(DRC).to have_received(:message).with(/try again after \d\d:\d\d\. Run `favor` to place the orb now\./)
        expect(instance).not_to have_received(:get_orb)
      end
    end

    it 'drops the "Run `favor`" advice once the unworthy replacement is spent' do
      UserVars.favor_unworthy_replaced = true
      bput_replying_to('favor' => ['You currently have 10 favors with the gods.'], 'tap my Kuniyo orb' => ['The orb is delicate.  Tapping it is not advised.'],
                       'rub my Kuniyo orb' => ['You sense that this Kuniyo orb is not deemed worthy to hold your required sacrifice.  Perhaps another would work at this time?'])

      expect { instance.check_favors }.to raise_error(SystemExit)
      expect(UserVars.favor_retry_stage).to eq('replace_spent')
      expect(DRC).to have_received(:message).with(/\Afavor check will try again after \d\d:\d\d\.\z/)
      expect(DRC).not_to have_received(:message).with(/Run `favor`/)
    end

    context 'when favor check stopped while replacing an unworthy orb' do
      let(:unworthy) do
        'You sense that this Kuniyo orb is not deemed worthy to hold your required sacrifice.  Perhaps another would work at this time?'
      end

      before do
        bput_replying_to('favor' => ['You currently have 10 favors with the gods.'], 'tap my Kuniyo orb' => ['The orb is delicate.  Tapping it is not advised.'],
                         'rub my Kuniyo orb' => [unworthy])
      end

      # OSXLich-Doug on #8594: the GET took an orb but no id was read, so the
      # replacement was spent while the stage stayed 'replace', and each
      # later favor check still said "Run `favor` to try now."
      it 'gives no "Run `favor`" advice when the orb was taken but no id was read, at the stop or while it waits' do
        allow(instance).to receive(:get_orb) { instance.remember_orb }

        expect { instance.check_favors }.to raise_error(SystemExit)
        expect(UserVars.favor_unworthy_replaced).to be(true)
        expect(DRC).to have_received(:message).with(/Could not tell the new Kuniyo orb from the unworthy one/)

        instance.check_favors

        expect(DRC).to have_received(:message).with(/favor check is waiting until \d\d:\d\d after: Could not tell/)
        expect(DRC).not_to have_received(:message).with(/Run `favor`/)
      end

      it 'gives no advice while it waits once a run by hand took an orb with no id read' do
        UserVars.favor_retry_after = now.to_i + 600
        UserVars.favor_retry_reason = 'Could not get 500 coppers for a wolverine primer, neither on hand nor from the Shard bank.'
        UserVars.favor_retry_stage = 'replace'
        allow(instance).to receive(:get_orb) { instance.remember_orb }

        expect { instance.finish_held_up_run }.to raise_error(SystemExit)
        expect(UserVars.favor_unworthy_replaced).to be(true)

        instance.check_favors

        expect(DRC).to have_received(:message).with(/favor check is waiting until \d\d:\d\d after: Could not get 500 coppers/)
        expect(DRC).not_to have_received(:message).with(/Run `favor`/)
      end

      it 'keeps the "Run `favor`" advice when it stopped before taking an orb (no coins)' do
        allow(instance).to receive(:get_orb) { instance.give_up('Could not get 500 coppers for a wolverine primer, neither on hand nor from the Shard bank, exiting.') }

        expect { instance.check_favors }.to raise_error(SystemExit)
        expect(UserVars.favor_retry_stage).to eq('replace')
        expect(UserVars.favor_unworthy_replaced).to be_falsey
        expect(DRC).to have_received(:message).with(/try again after \d\d:\d\d\. Run `favor` to try now\./)

        instance.check_favors

        expect(DRC).to have_received(:message).with(/waiting until \d\d:\d\d after: Could not get 500 coppers.* Run `favor` to try now\./)
      end
    end

    it 'never holds off a run started by hand' do
      expect { instance.give_up('No orb to take from the wood altar, exiting.') }.to raise_error(SystemExit)
      expect(UserVars.favor_retry_after).to be_nil
    end
  end

  # ===========================================================================
  # checkfavors -> favor check: where to change it, and whether it will work
  # ===========================================================================
  describe '#checkfavors_references' do
    # Shaped like a training list in a setup profile (profiles/Samples).
    let(:settings) do
      {
        training_list: [
          { 'skill' => %w[Small Edged Evasion], 'name' => 'Combat', 'scripts' => ['burgle start', 'checkfavors', 'pick'] },
          { 'skill' => 'Athletics', 'scripts' => ['checkfavors', 'athletics undergondola'] },
          { 'skill' => 'Theurgy', 'scripts' => ['favor check', 'theurgy'] }
        ],
        hunting_info: [{ 'zone' => 'rats', 'before' => ['checkfavors'] }],
        favor_god: 'Kuniyo',
        crossing_training: ['Athletics'],
        notes: 'run checkfavors daily'
      }
    end

    it 'finds every list entry that runs checkfavors, by a path a person can follow' do
      expect(instance.checkfavors_references(settings)).to eq(
        [
          'training_list > #1 (Combat) > scripts > #2',
          'training_list > #2 (Athletics) > scripts > #1',
          'hunting_info > #1 > before > #1'
        ]
      )
    end

    it 'does not count favor check, other scripts, or text that only mentions checkfavors' do
      settings = { training_list: [{ 'scripts' => ['favor check', 'checkfavorsx', 'run checkfavors'] }], notes: 'run checkfavors daily' }

      expect(instance.checkfavors_references(settings)).to be_empty
    end

    it 'finds checkfavors with arguments or stray spaces' do
      expect(instance.checkfavors_references(a: [' checkfavors ', 'CheckFavors now'])).to eq(['a > #1', 'a > #2'])
    end

    it 'finds nothing in empty or missing settings' do
      expect(instance.checkfavors_references({})).to be_empty
      expect(instance.checkfavors_references(nil)).to be_empty
    end
  end

  describe '#favor_setting_problems' do
    # As get_data gives it: an OpenStruct.
    let(:towns) do
      OpenStruct.new(
        'Shard'      => { 'favor_altar' => { 'id' => 11_381 }, 'favor_puzzle' => { 'id' => 12_413 } },
        'Crossing'   => { 'favor_altar' => { 'id' => 5865 }, 'favor_puzzle' => { 'id' => 1420 } },
        'Fang Cove'  => { 'bank' => {} },
        'Riverhaven' => { 'favor_altar' => { 'id' => 445 } }
      )
    end

    def problems_for(town, **settings)
      instance = build_instance(settings: OpenStruct.new(settings), hometown: town, hometown_data: towns[town])
      allow(instance).to receive(:get_data).with('town').and_return(towns)
      allow(instance).to receive(:get_data).with('theurgy').and_return(theurgy)
      instance.favor_setting_problems
    end

    it 'has none for the altar set-up the problem character uses' do
      expect(problems_for('Shard', favor_goal: 50, favor_god: 'Kuniyo', use_favor_altars: true, water_holder: 'vial')).to be_empty
    end

    # OSXLich-Doug on #8590: the report called Kuniyo (a light aspect) ready
    # for the puzzle, which takes only neutral Immortals.
    it 'calls a neutral favor_god ready for the puzzle and a light one not' do
      expect(problems_for('Crossing', favor_goal: 5, favor_god: 'Hodierna')).to be_empty
      expect(problems_for('Crossing', favor_goal: 5, favor_god: 'Kuniyo')).to eq(
        ["Kuniyo is not a neutral Immortal, and the favor puzzle takes only neutral ones (Everild, Hodierna, Meraud, Hav'roth): " \
         'set favor_god to one of them, or turn on use_favor_altars.']
      )
      expect(problems_for('Crossing', favor_goal: 5, favor_god: "hav'roth")).to be_empty
    end

    it 'asks nothing of favor_god for altars, whatever its aspect' do
      expect(problems_for('Shard', favor_goal: 5, favor_god: 'Kuniyo', use_favor_altars: true, water_holder: 'vial')).to be_empty
    end

    it 'counts favor_goal: .inf as favors on, with nothing to fix' do
      goal = YAML.unsafe_load_file(File.expand_path('../profiles/Samples/Bard/Karaleigh-setup.yaml', __dir__))['favor_goal']

      expect(problems_for('Crossing', favor_goal: goal, favor_god: 'Meraud')).to be_empty
    end

    it 'has none for the puzzle in a town with one' do
      expect(problems_for('Crossing', favor_goal: 30, favor_god: 'Hodierna')).to be_empty
    end

    it 'asks for favor_goal, favor_god and water_holder when they are missing' do
      expect(problems_for('Shard', use_favor_altars: true)).to eq(
        ['favor_goal is not set: set it to the number of favors to keep.',
         'favor_god is not set: set it to the Immortal whose favor you want.']
      )
      expect(problems_for('Shard', favor_goal: 50, favor_god: 'Kuniyo', use_favor_altars: true).last).to match(/water_holder is not set/)
    end

    it 'points a Fang Cove character at towns with a favor altar and a puzzle' do
      expect(problems_for('Fang Cove', favor_goal: 50, favor_god: 'Hodierna')).to eq(
        ['Fang Cove has no favor altar to place orbs on: set favor_town to one of Shard, Crossing, Riverhaven.',
         'Fang Cove has no favor puzzle: set favor_town to one of Shard, Crossing, or turn on use_favor_altars.']
      )
    end

    it "names the towns with favor_god's altar when the favor town has none" do
      problems = problems_for('Crossing', favor_goal: 50, favor_god: 'kuniyo', use_favor_altars: true, water_holder: 'vial')

      expect(problems).to eq(["Crossing has no Kuniyo altar. Kuniyo's altars are in Shard: set favor_town to one, or change favor_god."])
    end

    it 'does not call a set-up ready whose Immortal has no aspect for the primer (Alduath in Riverhaven)' do
      problems = problems_for('Riverhaven', favor_goal: 50, favor_god: 'Alduath', use_favor_altars: true, water_holder: 'vial')

      expect(problems).to eq(["base-theurgy gives no aspect or primer for Alduath, so favor can't use the Alduath altar: change favor_god."])
    end

    it 'lists nothing with favor_goal: 0, which turns favors off' do
      expect(problems_for('Fang Cove', favor_goal: 0)).to be_empty
    end

    it 'says an unknown favor town is unknown' do
      expect(problems_for('Atlantis', favor_goal: 50, favor_god: 'Kuniyo').last).to match(/Atlantis .* is not a town favor knows/)
    end

    it 'needs no favor_god with a favor saver' do
      expect(problems_for('Shard', favor_goal: 50, favor_saver: 'uthamar orb')).to be_empty
    end
  end

  describe '#report_checkfavors_move' do
    let(:instance) do
      settings = OpenStruct.new(favor_goal: 50, favor_god: 'Kuniyo', use_favor_altars: true, water_holder: 'vial',
                                training_list: [{ 'skill' => 'Athletics', 'scripts' => ['checkfavors'] }])
      build_instance(settings: settings, hometown: 'Shard', hometown_data: { 'favor_altar' => { 'id' => 11_381 } })
    end

    before { allow(instance).to receive(:get_data).with('town').and_return({}) }

    it 'says checkfavors is going, where to change it, and that the settings are ready, without a game command' do
      sent = bput_replying_to({})

      instance.report_checkfavors_move

      expect(sent).to be_empty
      expect(DRC).to have_received(:message).with(/checkfavors is being replaced by favor/).ordered
      expect(DRC).to have_received(:message).with('Your settings name checkfavors in one place. Change each to `favor check`:').ordered
      expect(DRC).to have_received(:message).with('  training_list > #1 (Athletics) > scripts > #1').ordered
      expect(DRC).to have_received(:message).with(
        "Your favor settings are ready: favor check keeps 50 favors with Kuniyo, getting orbs from Kuniyo's altar in Shard and placing them on the Shard favor altar."
      ).ordered
    end

    it 'describes an unlimited goal (.inf) instead of failing on it' do
      instance.instance_variable_set(:@settings, OpenStruct.new(favor_goal: Float::INFINITY, favor_god: 'Kuniyo', use_favor_altars: true, water_holder: 'vial'))

      instance.report_checkfavors_move

      expect(DRC).to have_received(:message).with(/favor check keeps as many favors as it can with Kuniyo/)
    end

    it 'says favor_goal: 0 needs nothing else instead of listing problems' do
      instance.instance_variable_set(:@settings, OpenStruct.new(favor_goal: 0))

      instance.report_checkfavors_move

      expect(DRC).to have_received(:message).with('favor_goal is 0, so favor check keeps no favors and needs no other favor settings.')
      expect(DRC).not_to have_received(:message).with(/Fix these favor settings/)
    end

    it 'says favor check is waiting, and why, when it is' do
      UserVars.favor_retry_after = Time.now.to_i + 600
      UserVars.favor_retry_reason = 'Could not find your vial (water_holder) to fill with holy water.'

      instance.report_checkfavors_move

      expect(DRC).to have_received(:message).with(/favor check is waiting until \d\d:\d\d before it walks again, after: Could not find your vial/)
    end

    it 'says a script started it when no setting names checkfavors, and lists what to fix' do
      instance.instance_variable_set(:@settings, OpenStruct.new(favor_god: 'Kuniyo'))

      instance.report_checkfavors_move

      expect(DRC).to have_received(:message).with(/No setting names checkfavors, so a script or alias started it/)
      expect(DRC).to have_received(:message).with(/Fix these favor settings/)
      expect(DRC).to have_received(:message).with('  favor_goal is not set: set it to the number of favors to keep.')
    end
  end

  # ===========================================================================
  # Which mode the arguments pick
  # ===========================================================================
  describe 'the arguments' do
    let(:called) { [] }

    before do
      $test_settings = OpenStruct.new(hometown: 'Shard', favor_god: 'Kuniyo')
      $test_data[:town] = { 'Shard' => {} }
      %i[check_favors get_orb use_puzzle use_altar prepare_altar].each do |name|
        allow_any_instance_of(CrossingFavor).to receive(name) { |_favor, *args| called << [name, *args] }
      end
    end

    def run_with(args)
      $parsed_args = OpenStruct.new(args)
      CrossingFavor.new
      called
    end

    it 'checkfavors reports the move, then keeps the favors' do
      allow_any_instance_of(CrossingFavor).to receive(:report_checkfavors_move) { called << [:report_checkfavors_move] }

      expect(run_with(check: 'check', checkfavors: 'checkfavors')).to eq([[:report_checkfavors_move], [:check_favors]])
    end

    it 'check keeps the favors and gets no orb itself' do
      expect(run_with(check: 'check')).to eq([[:check_favors]])
    end

    it 'no argument gets one orb the way the settings say' do
      expect(run_with({})).to eq([[:get_orb]])
    end

    it 'puzzle uses the puzzle' do
      expect(run_with(puzzle: 'puzzle')).to eq([[:use_puzzle]])
    end

    it 'an Immortal uses that altar' do
      expect(run_with(immortal: 'chadatru')).to eq([[:prepare_altar, 'Chadatru'], [:use_altar]])
    end

    # mrhoribu on #8594: ids change at each login, so a run by hand after a
    # placement stop must find the orb again, not trust the remembered id.
    context 'after favor check stopped while placing a full orb' do
      let(:tapped) { 'The orb is delicate.  Tapping it is not advised.' }
      let(:no_orb) { 'I could not find what you were referring to.' }
      let(:ready) do
        'The Kuniyo orb feels warm to your touch and has a strong, steady glow.  The strange tugging sensation is gone, ' \
          'leading you to believe that your sacrifice is properly prepared.'
      end
      let(:not_ready) do
        'As you rub the Kuniyo orb, it glows slightly more intensely and you feel a strange tugging, as if something has been ' \
          'moved from you to the orb.  You sense, though, that your sacrifice is not yet fully prepared.'
      end

      before do
        UserVars.favor_retry_after = Time.now.to_i + 600
        UserVars.favor_retry_stage = 'place'
        allow_any_instance_of(CrossingFavor).to receive(:place_orb) { called << [:place_orb] }
      end

      it 'places the full orb found by name when no id is remembered, and buys none' do
        bput_replying_to('tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [ready])

        expect(run_with({})).to eq([[:place_orb]])
        expect(UserVars.favor_retry_after).to be_nil
        expect(UserVars.favor_retry_stage).to be_nil
      end

      it 'places the full orb when the remembered id went stale at a relogin' do
        UserVars.favor_orb_id = '131285072'
        UserVars.favor_orb_god = 'Kuniyo'
        sent = bput_replying_to('tap #131285072' => [no_orb], 'tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [ready])

        expect(run_with({})).to eq([[:place_orb]])
        expect(sent).to eq(['tap #131285072', 'tap my Kuniyo orb', 'rub my Kuniyo orb'])
      end

      it 'gets a new orb when the full one is gone (placed by hand)' do
        bput_replying_to('tap my Kuniyo orb' => [no_orb])

        expect(run_with({})).to eq([[:get_orb]])
      end

      it 'buys nothing while the orb it finds is still filling' do
        bput_replying_to('tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [not_ready])

        expect(run_with({})).to eq([])
        expect(DRC).to have_received(:message).with("Your Kuniyo orb isn't full yet; favor check will place it when it is.")
      end
    end

    # OSXLich-Doug on #8594: following "Run `favor`" after a stopped
    # replacement bought an orb without counting it, so a relogin later
    # bought another.
    context 'after favor check stopped while replacing an unworthy orb' do
      let(:tapped) { 'The orb is delicate.  Tapping it is not advised.' }
      let(:unworthy) do
        'You sense that this Kuniyo orb is not deemed worthy to hold your required sacrifice.  Perhaps another would work at this time?'
      end

      before do
        UserVars.favor_retry_after = Time.now.to_i + 600
        UserVars.favor_retry_stage = 'replace'
        allow_any_instance_of(CrossingFavor).to receive(:get_orb) do |favor|
          called << [:get_orb]
          $right_hand = 'glowing Kuniyo orb'
          $hand_ids = { 'glowing Kuniyo orb' => '131300000' }
          favor.remember_orb
        end
      end

      it 'rechecks the orb, and counts the orb it gets as the replacement' do
        bput_replying_to('tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [unworthy])

        expect(run_with({})).to eq([[:get_orb]])
        expect(UserVars.favor_unworthy_replaced).to be(true)
        expect(UserVars.favor_retry_after).to be_nil
      end

      it 'buys nothing when the replacement is already spent' do
        UserVars.favor_retry_stage = 'replace_spent'
        UserVars.favor_unworthy_replaced = true
        bput_replying_to('tap my Kuniyo orb' => [tapped], 'rub my Kuniyo orb' => [unworthy])

        expect { run_with({}) }.to raise_error(SystemExit)
        expect(called).to be_empty
      end
    end

    it "a run by hand that gets its orb clears favor check's wait" do
      UserVars.favor_retry_after = Time.now.to_i + 600

      run_with({})

      expect(UserVars.favor_retry_after).to be_nil
    end
  end
end
