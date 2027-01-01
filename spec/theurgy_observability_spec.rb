# frozen_string_literal: true

require 'ostruct'
require 'yaml'

load_lic_class('theurgy.lic', 'TheurgyActions')

# Layer 18 (observability; R-12, R-13, R-31, R-47): every way a ritual or
# commune ends early, and every step the settings ask for that startup
# leaves out of the plan, says why with the "Theurgy: " prefix. Control
# flow is unchanged: each example checks the return value the method gave
# before this layer as well as the line.
#
# Game lines: FAVOR's "Your most recent favor was granted by Urrem'tier."
# (player log, 2025-12-08) and "You are not currently favored by the
# gods!" (game logs, 2023); the sirese replies from the 2022-01-04 mat run
# (21:44:25-34); COMBINE's refusal "You must be holding both substances to
# combine them." (player log, 2026-12-29). Where a stub returns a
# pattern's own text (bput gives the text it matched) or '' (bput's
# timeout), no game line is claimed.
RSpec.describe TheurgyActions, 'saying why steps end early' do
  let(:actions) do
    described_class.allocate.tap do |a|
      a.instance_variable_set(:@settings, OpenStruct.new)
      a.instance_variable_set(:@data, {})
      a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
      a.instance_variable_set(:@water_holder, 'chalice')
    end
  end

  let(:messages) { [] }

  before do
    allow(DRC).to receive(:message) { |text| messages << text }
    allow(actions).to receive(:pause)
    allow(actions).to receive(:waitrt?)
    allow(actions).to receive(:fput)
  end

  # R-31: the invasion check exited with no word.
  describe '#sirese_seed at an invaded gathering spot' do
    before do
      actions.instance_variable_set(:@settings, OpenStruct.new(ignored_npcs: %w[cat]))
      actions.instance_variable_set(:@data, { 'gather_sirese' => { 'id' => 2290 }, 'plant_sirese' => { 'id' => 2291 } })
      allow(actions).to receive(:holy_water?).and_return(true)
      allow(actions).to receive(:safe_walk_to).and_return(true)
      allow(DRC).to receive(:bput).and_return('')
    end

    it 'names the creatures and the room, says what to do, then still stops the script' do
      DRRoom.npcs = %w[cat moradu goblin]

      expect { actions.sirese_seed }.to raise_error(SystemExit)

      expect(DRC).to have_received(:message).with(
        'Theurgy: stopping theurgy at the sirese seed gathering spot (room 2290): moradu, goblin here may be an invasion. ' \
        'Add any harmless creature (a pet) to ignored_npcs.'
      )
      expect(DRC).not_to have_received(:bput).with('gather seed', any_args)
    end

    it 'says nothing of an invasion when only ignored creatures are there' do
      DRRoom.npcs = %w[cat]
      allow(DRC).to receive(:bput).with('gather seed', any_args).and_return('You find a tiny')
      allow(DRC).to receive(:bput).with('plant seed', any_args).and_return('You carefully dig a hole')
      allow(actions).to receive(:with_water_holder).and_return(true)

      expect(actions.sirese_seed).to be(true)

      expect(DRC).not_to have_received(:message)
    end
  end

  # R-47: the research refusal was a bare echo; a refused candle or an
  # unknown STUDY WALL reply said nothing.
  describe '#study_wall skipping the study' do
    before do
      allow(actions).to receive(:walked_to?).and_return(true)
      allow(actions).to receive(:moved?).and_return(true)
      allow(actions).to receive(:arrived?).and_return(true)
      allow(actions).to receive(:move)
      allow(actions).to receive(:echo)
    end

    it 'says the candle did not open the hatch, quoting the refusal, and walks on with true as before' do
      allow(DRC).to receive(:bput).with('pull candle', any_args).and_return('You tug at the silver candlestick but it')

      expect(actions.study_wall).to be(true)

      expect(DRC).not_to have_received(:bput).with('study wall', any_args)
      expect(actions).not_to have_received(:move).with('go small hatch')
      expect(DRC).to have_received(:message).with(
        'Theurgy: not studying the sigils in the study_wall ritual: PULL CANDLE did not open the hatch ' \
        '(the game said "You tug at the silver candlestick but it"); walking on.'
      )
    end

    it 'says PULL CANDLE got no reply theurgy knows when it times out' do
      allow(DRC).to receive(:bput).with('pull candle', any_args).and_return('')

      expect(actions.study_wall).to be(true)

      expect(DRC).to have_received(:message).with(
        'Theurgy: not studying the sigils in the study_wall ritual: PULL CANDLE did not open the hatch ' \
        '(no reply theurgy knows); walking on.'
      )
    end

    it 'says STUDY WALL got no reply theurgy knows, and still leaves through the hatch' do
      allow(DRC).to receive(:bput).with('pull candle', any_args).and_return('You grasp hold of the silver candlestick and pull it back')
      allow(DRC).to receive(:bput).with('study wall', any_args).and_return('')

      expect(actions.study_wall).to be(true)

      expect(actions).to have_received(:move).with('go small hatch')
      expect(actions).not_to have_received(:echo)
      expect(DRC).to have_received(:message).with(
        'Theurgy: not studying the sigils in the study_wall ritual: STUDY WALL got no reply theurgy knows; leaving the chamber.'
      )
    end
  end

  describe '#get_prayer_chain? with no inventory read' do
    ['What were you referring to', 'I could not find'].each do |reply|
      it "says GET PRAYER CHAIN found none when it gets '#{reply}'" do
        allow(DRC).to receive(:bput).with('get prayer chain', any_args).and_return(reply)

        expect(actions.get_prayer_chain?).to be(false)

        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the meditate_bead ritual: GET PRAYER CHAIN found no prayer chain (the game said \"#{reply}\"); " \
          'carry one, worn or in a container you wear.'
        )
      end
    end

    it 'says nothing when the chain comes to hand' do
      allow(DRC).to receive(:bput).with('get prayer chain', any_args).and_return('You get')

      expect(actions.get_prayer_chain?).to be(true)

      expect(DRC).not_to have_received(:message)
    end

    # bput's timeout (''): before, true with nothing said, and
    # meditate_bead then blamed LOOK AT MY CHAIN.
    it 'says GET PRAYER CHAIN got no reply and gives false when it times out with no chain in hand' do
      allow(DRC).to receive(:bput).with('get prayer chain', any_args).and_return('')
      allow(DRCI).to receive(:in_hands?).with('prayer chain').and_return(false)

      expect(actions.get_prayer_chain?).to be(false)

      expect(messages).to eq(
        ['Theurgy: skipping the meditate_bead ritual: GET PRAYER CHAIN got no reply theurgy knows, and no prayer chain ' \
         'is in your hands; check where your prayer chain is.']
      )
    end

    it 'goes on with no word when GET PRAYER CHAIN times out but the chain is in hand' do
      allow(DRC).to receive(:bput).with('get prayer chain', any_args).and_return('')
      allow(DRCI).to receive(:in_hands?).with('prayer chain').and_return(true)

      expect(actions.get_prayer_chain?).to be(true)

      expect(DRC).not_to have_received(:message)
    end
  end

  # A worn chain or badge that WEAR doesn't put back on stays in a hand.
  describe 'wearing again what a step took off' do
    before do
      actions.instance_variable_set(:@prayer_chain, '#80020')
      actions.instance_variable_set(:@worn_chain, true)
    end

    ['Wear what?', ''].each do |reply|
      it "says the prayer chain wasn't worn again when WEAR gets #{reply.inspect}" do
        allow(DRC).to receive(:bput).with('wear #80020', any_args).and_return(reply)

        expect(actions.replace_prayer_chain).to be(false)

        said = reply.empty? ? 'no reply theurgy knows' : "the game said \"#{reply}\""
        expect(messages).to eq(
          ["Theurgy: couldn't wear your prayer chain again after the meditate_bead ritual (#{said}); check your hands."]
        )
      end
    end

    ['You attach', 'You are already wearing that'].each do |reply|
      it "says nothing when WEAR gets #{reply.inspect}" do
        allow(DRC).to receive(:bput).with('wear #80020', any_args).and_return(reply)

        expect(actions.replace_prayer_chain).to be(true)

        expect(DRC).not_to have_received(:message)
      end
    end

    it 'says the pilgrim badge wasn\'t worn again when WEAR gets no reply, and still counts the prayer as before' do
      allow(DRC).to receive(:bput).with('remove pilgrim badge', any_args).and_return('You take off')
      allow(DRC).to receive(:bput).with('wear pilgrim badge', any_args).and_return('')

      expect(actions.pray_badge).to be(true)

      expect(actions).to have_received(:fput).with('pray pilgrim badge')
      expect(messages).to eq(
        ["Theurgy: couldn't wear your pilgrim badge again after the pray_badge ritual (no reply theurgy knows); check your hands."]
      )
    end

    it 'says nothing when the pilgrim badge is worn again' do
      allow(DRC).to receive(:bput).with('remove pilgrim badge', any_args).and_return('You take off')
      allow(DRC).to receive(:bput).with('wear pilgrim badge', any_args).and_return('You put on a')

      expect(actions.pray_badge).to be(true)

      expect(DRC).not_to have_received(:message)
    end
  end

  describe 'putting back what a step took out' do
    before do
      allow(DRCI).to receive(:put_away_item?).and_return(false)
    end

    it 'says the prayer chain stayed out when its PUT fails' do
      actions.instance_variable_set(:@prayer_chain, '#80020')
      actions.instance_variable_set(:@worn_chain, false)

      expect(actions.replace_prayer_chain).to be(false)

      expect(DRC).to have_received(:message).with(
        "Theurgy: couldn't put your prayer chain back in your traveler's pack (theurgy_supply_container) after " \
        'the meditate_bead ritual; check your hands.'
      )
    end

    it 'says the pilgrim badge stayed out when its PUT fails, and still counts the prayer as before' do
      allow(DRC).to receive(:bput).with('remove pilgrim badge', any_args).and_return('Remove what')
      allow(actions).to receive(:get_badge).and_return('#80010')

      expect(actions.pray_badge).to be(true)

      expect(DRC).to have_received(:message).with(
        "Theurgy: couldn't put your pilgrim badge back in your traveler's pack (theurgy_supply_container) after " \
        'the pray_badge ritual; check your hands.'
      )
    end

    it 'says the herb stayed out when a failed rub can\'t put it back' do
      allow(actions).to receive(:get_supply).and_return('#80030')
      allow(DRC).to receive(:bput).with('rub my sage', any_args).and_return('')

      expect(actions.rubbed?('sage', 'the bathe ritual')).to be(false)

      expect(messages).to eq(
        ['Theurgy: ending the bathe ritual: rubbing your sage did not work (no reply theurgy knows).',
         "Theurgy: couldn't put your sage back in your traveler's pack (theurgy_supply_container) after the bathe ritual; check your hands."]
      )
    end

    # The invocation concluded; only the PUT failed. Before, false with
    # nothing said.
    it 'says the golden parchment stayed out when its PUT fails after the invocation concluded' do
      allow(actions).to receive(:supply_ids).and_return(['80008'])
      allow(actions).to receive(:walked_to?).and_return(true)
      allow(actions).to receive(:get_supply).and_return('#80008')
      allow(actions).to receive(:game_line_within_timeout).and_return('You conclude')

      expect(actions.embarass_myself).to be(false)

      expect(messages).to eq(
        ["Theurgy: couldn't put your golden parchment back in your traveler's pack (theurgy_supply_container) after " \
         'the embarass_myself ritual; check your hands.']
      )
    end

    it 'says the unused taffelberries stayed out when their PUT fails after Truffenyi did not answer' do
      allow(DRCI).to receive(:stow_hands)
      allow(actions).to receive(:spell_known?).and_return(false)
      allow(actions).to receive(:in_supply_container?).and_return(true)
      allow(actions).to receive(:get_supply).and_return('#80013')
      allow(actions).to receive(:communed?).and_return(false)
      allow(DRC).to receive(:right_hand).and_return('some taffelberries')

      expect(actions.commune_truffenyi).to be(false)

      expect(actions).to have_received(:fput).with('get #80013')
      expect(messages).to eq(
        ["Theurgy: couldn't put your taffelberries back in your traveler's pack (theurgy_supply_container) after " \
         'the Truffenyi commune; check your hands.']
      )
    end

    # The sprinkle and the pour may use the last of the oil or wine: a
    # failed PUT then has nothing to put back.
    it 'says nothing of a failed PUT for an item the step may have used up when no hand holds it' do
      allow(DRCI).to receive(:in_hands?).with('#80040').and_return(false)

      expect(actions.put_supply_back('#80040', 'holy oil', 'the Kertigen commune', may_be_used_up: true)).to be(false)

      expect(DRC).not_to have_received(:message)
    end

    it 'says a failed PUT for an item the step may have used up when a hand still holds it' do
      allow(DRCI).to receive(:in_hands?).with('#80040').and_return(true)

      expect(actions.put_supply_back('#80040', 'holy oil', 'the Kertigen commune', may_be_used_up: true)).to be(false)

      expect(messages).to eq(
        ["Theurgy: couldn't put your holy oil back in your traveler's pack (theurgy_supply_container) after " \
         'the Kertigen commune; check your hands.']
      )
    end

    it 'says nothing more when the PUT works' do
      allow(DRCI).to receive(:put_away_item?).and_return(true)

      expect(actions.put_supply_back('#80010', 'pilgrim badge', 'the pray_badge ritual')).to be(true)

      expect(DRC).not_to have_received(:message)
    end
  end

  describe '#pray_badge with no REMOVE reply' do
    it 'says it prayed on nothing, and still gives true as before' do
      allow(DRC).to receive(:bput).with('remove pilgrim badge', any_args).and_return('')

      expect(actions.pray_badge).to be(true)

      expect(actions).not_to have_received(:fput).with('pray pilgrim badge')
      expect(DRC).to have_received(:message).with(
        'Theurgy: not praying on your pilgrim badge: REMOVE PILGRIM BADGE got no reply theurgy knows; ' \
        'check whether it is still worn or in your hands.'
      )
    end
  end

  describe '#clean_anloral skipped' do
    before do
      actions.instance_variable_set(:@immortal_to_aspect, { "Urrem'tier" => 'cobra' })
    end

    it 'says FAVOR shows no favor to name the pin by' do
      allow(DRC).to receive(:bput).with('favor', any_args).and_return('You are not currently favored')

      expect(actions.clean_anloral).to be(false)

      expect(DRC).to have_received(:message).with(
        "Theurgy: skipping the clean_anloral ritual: FAVOR says you are not favored, so theurgy can't tell which anloral pin to clean."
      )
    end

    it 'says FAVOR got no reply theurgy knows' do
      allow(DRC).to receive(:bput).with('favor', any_args).and_return('')

      expect(actions.clean_anloral).to be(false)

      expect(DRC).to have_received(:message).with(
        "Theurgy: skipping the clean_anloral ritual: FAVOR got no reply theurgy knows, so theurgy can't tell which anloral pin to clean."
      )
    end

    it 'names the god base-theurgy.yaml gives no aspect for' do
      actions.instance_variable_set(:@immortal_to_aspect, {})
      allow(DRC).to receive(:bput).with('favor', any_args).and_return("Your most recent favor was granted by Urrem'tier.")

      expect(actions.clean_anloral).to be(false)

      expect(DRC).to have_received(:message).with(
        "Theurgy: skipping the clean_anloral ritual: base-theurgy.yaml's immortal_to_aspect names no aspect for Urrem'tier."
      )
    end

    {
      'It is clean'      => 'your cobra pin is clean',
      'I could not find' => 'LOOK MY COBRA PIN found no cobra pin on you (the game said "I could not find")',
      ''                 => 'LOOK MY COBRA PIN got no reply theurgy knows'
    }.each do |reply, clause|
      it "says why when LOOK gives #{reply.inspect}" do
        allow(DRC).to receive(:bput).with('favor', any_args).and_return("Your most recent favor was granted by Urrem'tier.")
        allow(DRC).to receive(:bput).with('look my cobra pin', any_args).and_return(reply)
        allow(actions).to receive(:holy_water?)

        expect(actions.clean_anloral).to be(false)

        expect(actions).not_to have_received(:holy_water?)
        expect(messages).to eq(["Theurgy: skipping the clean_anloral ritual: #{clause}."])
      end
    end
  end

  # Layer 15's notes: the combine refusal said "not buying more" twice when
  # the put back then failed, and the both-hands-full line quoted no reply.
  describe 'stowing bought incense' do
    let(:item) { { name: 'incense', stackable: true, parts: 10 } }

    it 'says "not buying more" once when the refused COMBINE is followed by a failed PUT' do
      allow(DRCI).to receive(:in_hands?).with('incense').and_return(true)
      allow(DRCI).to receive(:held_id).and_return('90001')
      allow(DRCI).to receive(:put_away_item?).and_return(false)

      expect(actions.combine_refused(item, 'You must be holding both substances to combine them.')).to be(false)

      expect(messages).to eq(
        ["Theurgy: couldn't combine the incense you bought with the incense from your traveler's pack (theurgy_supply_container): " \
         'one of them is not in your hands (the game said "You must be holding both substances to combine them."); ' \
         'not buying more incense.',
         "Theurgy: couldn't put the incense in your hands back in your traveler's pack (theurgy_supply_container) either; " \
         'it is still in your hands.']
      )
    end

    it 'says nothing more when the refused COMBINE is followed by a PUT that works' do
      allow(DRCI).to receive(:in_hands?).with('incense').and_return(true)
      allow(DRCI).to receive(:held_id).and_return('90001')
      allow(DRCI).to receive(:put_away_item?).and_return(true)

      expect(actions.combine_refused(item, 'You must be holding both substances to combine them.')).to be(false)

      expect(messages.size).to eq(1)
      expect(DRCI).to have_received(:put_away_item?).with('#90001', "traveler's pack")
    end

    it 'quotes the COMBINE reply when both stacks are still in hand after it' do
      allow(actions).to receive(:fetch_stack).and_return('#80009')
      allow(DRC).to receive(:bput).with('combine incense with incense', any_args).and_return('')
      allow(actions).to receive(:hands_full?).and_return(true)
      allow(DRCI).to receive(:put_away_item?).and_return(true)

      expect(actions.stow_bought(item, '#90001')).to be(true)

      expect(DRC).to have_received(:message).with(
        "Theurgy: couldn't combine the incense you bought with the incense from your traveler's pack (theurgy_supply_container): " \
        'after COMBINE (no reply theurgy knows) both are still in your hands, so both go back as stacks of their own.'
      )
    end
  end
end

# R-13: steps the settings ask for that the startup plan leaves out
# (circle, skill, setting, spell and town-data gates) used to vanish with no
# word. Town data is the real base-theurgy.yaml.
RSpec.describe TheurgyActions, 'saying why steps asked for are not planned' do
  let(:settings) do
    OpenStruct.new(hometown: 'Shard', theurgy_supply_container: "traveler's pack", water_holder: 'chalice',
                   immortal_aspect: 'ox', theurgy_blacklist: [], theurgy_whitelist: [], communes: [],
                   theurgy_supply_levels: {}, tithe: false)
  end

  before do
    $test_data.theurgy = YAML.unsafe_load_file(File.expand_path('../data/base-theurgy.yaml', __dir__))
    DRStats.circle = 20
    DRSkill._set_rank('Engineering', 50)
    DRSkill._set_rank('Outdoorsmanship', 50)
    DRSpells._set_known_spells({ 'Bless' => true })
    allow(DRC).to receive(:message)
    allow(DRCI).to receive(:count_items).and_return(0)
    allow(DRCI).to receive(:count_items_in_container).and_return(0)
    allow(DRCI).to receive(:count_item_parts).and_return(0)
    allow(DRCI).to receive(:wearing?).and_return(false)
  end

  def unplanned_lines
    lines = []
    allow(DRC).to receive(:message) { |text| lines << text }
    yield
    lines.grep(/not planned this run|theurgy knows; the communes are/)
  end

  it 'names each whitelisted ritual left out in Shard and what it needs, in one line' do
    settings.theurgy_whitelist = %w[pray_badge study_wall refectory carve_bead dance bathe]
    DRStats.circle = 5

    lines = unplanned_lines { described_class.new(settings) }

    expect(lines).to eq(
      ['Theurgy: these steps theurgy_whitelist or communes names are not planned this run. ' \
       'study_wall: is only done in Crossing (theurgy uses Shard, from hometown) and needs circle 30 (you are circle 5); ' \
       'refectory: is only done in Crossing (theurgy uses Shard, from hometown); ' \
       'carve_bead: needs Engineering above 140 (you have 50); ' \
       'bathe: base-theurgy.yaml names no bath for Shard; ' \
       'dance: needs circle 10 (you are circle 5).']
    )
  end

  # With theurgy_town set, the town theurgy uses is not the hometown: the
  # clause names the town and the setting that chose it (review on #8669).
  it 'names the town theurgy uses and its setting, not the hometown, when theurgy_town picks a town' do
    settings.hometown = 'Crossing'
    settings.theurgy_town = 'Shard'
    settings.theurgy_whitelist = %w[pray_badge refectory]

    lines = unplanned_lines { described_class.new(settings) }

    expect(lines).to eq(
      ['Theurgy: these steps theurgy_whitelist or communes names are not planned this run. ' \
       'refectory: is only done in Crossing (theurgy uses Shard, from theurgy_town).']
    )
  end

  it 'leaves out a ritual theurgy_blacklist names, though theurgy_whitelist names it too' do
    settings.theurgy_whitelist = %w[pray_badge study_wall]
    settings.theurgy_blacklist = %w[study_wall]

    lines = unplanned_lines { described_class.new(settings) }

    expect(lines).to be_empty
  end

  it 'says nothing of rituals when theurgy_whitelist is blank, though Crossing-only rituals are left out' do
    lines = unplanned_lines { described_class.new(settings) }

    expect(lines).to be_empty
  end

  # profiles/base.yaml's theurgy_whitelist names every ritual and its
  # communes every commune, with tithe off and no immortal_aspect: no step
  # is picked by the user there, so nothing is said, at any circle or
  # town, though many steps are left out.
  describe 'with the real profiles/base.yaml settings' do
    let(:base) { YAML.unsafe_load_file(File.expand_path('../profiles/base.yaml', __dir__)) }

    def base_settings(town, overrides = {})
      OpenStruct.new(base.merge('hometown' => town, 'theurgy_supply_container' => "traveler's pack",
                                'water_holder' => 'chalice').merge(overrides))
    end

    [['Shard', 40], ['Crossing', 15], ['Riverhaven', 80], ['Leth Deriel', 5]].each do |town, circle|
      it "says nothing of steps not planned in #{town} at circle #{circle}" do
        DRStats.circle = circle

        lines = unplanned_lines { described_class.new(base_settings(town)) }

        expect(lines).to be_empty
      end
    end

    it 'still names a step left out once theurgy_whitelist picks some rituals' do
      DRStats.circle = 40
      whitelist = base['theurgy_whitelist'] - %w[tithe]

      lines = unplanned_lines { described_class.new(base_settings('Shard', 'theurgy_whitelist' => whitelist, 'communes' => %w[Truffenyi])) }

      expect(lines).to eq(
        ['Theurgy: these steps theurgy_whitelist or communes names are not planned this run. ' \
         'study_wall: is only done in Crossing (theurgy uses Shard, from hometown); ' \
         'refectory: is only done in Crossing (theurgy uses Shard, from hometown); ' \
         'carve_bead: needs Engineering above 140 (you have 50) and needs immortal_aspect set; ' \
         'bathe: base-theurgy.yaml names no bath for Shard; ' \
         'meditate_bead: needs immortal_aspect set; ' \
         'Truffenyi commune: needs circle 61 (you are circle 40).']
      )
    end
  end

  it 'names the altar-only rituals a prayer mat replaces' do
    settings.theurgy_use_prayer_mat = true
    settings.prayer_mat = 'prayer tapestry'
    settings.theurgy_prayer_mat_room = 1900
    settings.theurgy_whitelist = %w[pray_badge clean_altar recite_prayer]

    lines = unplanned_lines { described_class.new(settings) }

    expect(lines).to eq(
      ['Theurgy: these steps theurgy_whitelist or communes names are not planned this run. ' \
       'clean_altar: is done only at the altar, and theurgy_use_prayer_mat is on; ' \
       'recite_prayer: is done only at the altar, and theurgy_use_prayer_mat is on.']
    )
  end

  it 'names each chosen commune left out and the circle or skill it needs' do
    settings.communes = %w[Eluned Truffenyi Kertigen]
    DRStats.circle = 5
    DRSkill._set_rank('Outdoorsmanship', 10)

    lines = unplanned_lines { described_class.new(settings) }

    expect(lines).to eq(
      ['Theurgy: these steps theurgy_whitelist or communes names are not planned this run. ' \
       'Eluned commune: needs Outdoorsmanship above 20 (you have 10); ' \
       'Truffenyi commune: needs circle 61 (you are circle 5); ' \
       'Kertigen commune: needs circle 9 (you are circle 5).']
    )
  end

  it 'says which communes entries are no commune theurgy knows' do
    settings.communes = %w[eluned Tamsine Chadatru]

    lines = unplanned_lines { described_class.new(settings) }

    expect(lines).to eq(
      ['Theurgy: communes names eluned, Chadatru, which are not communes theurgy knows; ' \
       'the communes are Eluned, Truffenyi, Tamsine, Kertigen (capitalised as here).']
    )
  end

  it 'names a single unknown communes entry in the singular' do
    settings.communes = %w[Tamsine Chadatru]

    lines = unplanned_lines { described_class.new(settings) }

    expect(lines).to eq(
      ['Theurgy: communes names Chadatru, which is no commune theurgy knows; ' \
       'the communes are Eluned, Truffenyi, Tamsine, Kertigen (capitalised as here).']
    )
  end

  it 'says nothing of communes left out when the communes setting names every commune' do
    settings.communes = %w[Eluned Truffenyi Tamsine Kertigen]
    DRStats.circle = 5

    lines = unplanned_lines { described_class.new(settings) }

    expect(lines).to be_empty
  end

  it 'says nothing when every step asked for is planned' do
    settings.theurgy_whitelist = %w[pray_badge kiss_altar]
    settings.communes = %w[Tamsine]

    lines = unplanned_lines { described_class.new(settings) }

    expect(lines).to be_empty
  end

  # The gate clauses copy all_rituals' and get_communes' gates; these keep
  # the copies in step: a step is planned exactly when no clause says
  # what it lacks.
  # The circles and ranks sit on each side of every gate: Tamsine (3),
  # Eluned (4), Kertigen (9), dance (10), study_wall (30), Truffenyi (61),
  # Engineering 140 and Outdoorsmanship 20.
  describe 'the gate clauses agree with the plan' do
    towns = ['Crossing', 'Shard', 'Riverhaven', 'Leth Deriel']
    circles = [1, 2, 3, 4, 8, 9, 10, 29, 30, 60, 61]
    ranks = [[140, 20], [141, 21]]
    cases = towns.product(circles, [nil, 'prayer tapestry'], ranks, [true, false])

    cases.each do |town, circle, mat, (engineering, outdoorsmanship), bless|
      it "agrees in #{town} at circle #{circle}, mat #{mat.inspect}, Engineering #{engineering}, " \
         "Outdoorsmanship #{outdoorsmanship}, Bless #{bless}" do
        DRStats.circle = circle
        DRSkill._set_rank('Engineering', engineering)
        DRSkill._set_rank('Outdoorsmanship', outdoorsmanship)
        DRSpells._set_known_spells(bless ? { 'Bless' => true } : {})
        actions = described_class.allocate
        actions.instance_variable_set(:@settings, OpenStruct.new(tithe: circle.odd?))
        actions.instance_variable_set(:@hometown, town)
        actions.instance_variable_set(:@data, $test_data.theurgy[town] || {})
        actions.instance_variable_set(:@immortal_aspect, ('ox' if circle > 9))
        actions.instance_variable_set(:@prayer_mat, mat)
        actions.instance_variable_set(:@chosen_communes, described_class::COMMUNES)

        rituals = actions.all_rituals.map { |r| r[:method] }
        communes = actions.get_communes.map { |c| c[:name] }

        described_class::RITUALS.each do |method|
          expect(actions.ritual_gate_clauses(method).empty?).to eq(rituals.include?(method)), method.to_s
        end
        described_class::COMMUNES.each do |name|
          expect(actions.commune_gate_clauses(name).empty?).to eq(communes.include?(name.downcase.to_sym)), name
        end
      end
    end
  end
end
