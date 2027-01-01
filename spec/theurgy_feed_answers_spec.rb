# frozen_string_literal: true

require 'ostruct'

load_lic_class('theurgy.lic', 'TheurgyActions')

# The startup inventory read (one Lich::Common::Inventory.refresh) lists
# every item on the character by id, a container's contents included, and
# what this run buys lands in hand, where the hand gives its id. So every
# item question the read and this run's own record can answer is answered
# with no command: whether the water_holder holds holy water, whether flint
# is at hand, whether holy oil, taffelberries or the golden parchment are in
# the supply container, and where a supply is got from. With no read, the
# commands go out as before.
#
# Feed names: a chalice's holy water is listed as its child,
# name="some,holy,water"; plain water is name="some,,water" (player log,
# 2026-12-30).
RSpec.describe TheurgyActions, 'answering item questions from the startup read' do
  let(:actions) do
    described_class.allocate.tap do |a|
      a.instance_variable_set(:@settings, OpenStruct.new(theurgy_supply_levels: {}))
      a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
      a.instance_variable_set(:@water_holder, 'chalice')
      a.instance_variable_set(:@rituals, [{ method: :clean_altar, items: [] }])
      a.instance_variable_set(:@communes, [{ name: :tamsine, method: :commune_tamsine, items: [] }])
      a.instance_variable_set(:@item_info, {})
      a.instance_variable_set(:@data, {})
      a.instance_variable_set(:@hometown, 'Shard')
    end
  end

  # The worn traveler's pack, as GameObj.inv and the feed list it.
  let(:worn_pack) { OpenStruct.new(id: '70001', noun: 'pack', name: "scuffed traveler's pack") }
  let(:pack) do
    double("feed a scuffed traveler's pack", id: '70001', long: "a scuffed traveler's pack", name: "a scuffed traveler's pack",
                                             noun: 'pack', relation: 'worn', parent_item: nil, container?: true, closed?: false,
                                             opaque?: false, in_selector: nil, worn?: true, held?: false)
  end
  let(:chalice) { feed_item('80040', 'a silver chalice', parent: pack) }

  # An item as the feed lists it, in +parent+ (worn when +parent+ is nil).
  def feed_item(id, long, parent:)
    double("feed #{long}", id: id, long: long, name: long, noun: long.split.last, relation: parent ? 'in' : 'worn',
                           parent_item: parent, container?: false, closed?: false, opaque?: false, in_selector: nil,
                           worn?: parent.nil?, held?: false)
  end

  # The startup read lists these items, with the pack.
  def feed_shows(*items)
    all = [pack, *items]
    snapshot = double('feed snapshot', all: all, worn: all.select(&:worn?))
    allow(snapshot).to receive(:[]) { |id| all.find { |item| item.id == id.to_s } }
    actions.instance_variable_set(:@snapshot, snapshot)
  end

  # A supply this run bought, as buy_into_hand records it: by the id the
  # hand gave.
  def bought(id, name)
    actions.took_out("##{id}", name)
  end

  def planned_steps
    (actions.instance_variable_get(:@rituals) + actions.instance_variable_get(:@communes)).map { |s| s[:name] || s[:method] }
  end

  before do
    $worn_items = [worn_pack]
    allow(DRC).to receive(:message)
    allow(DRC).to receive(:bput).and_return('')
    allow(DRCI).to receive(:get_item?).and_call_original
    allow(DRCI).to receive(:put_away_item?).and_call_original
    allow(DRCI).to receive(:inside?).and_call_original
    allow(DRCI).to receive(:exists?).and_call_original
  end

  describe 'the holy water in the water_holder' do
    it 'keeps the steps at startup, sending no GET, TAP or PUT, when the read shows holy water in the holder' do
      feed_shows(chalice, feed_item('80041', 'some holy water', parent: chalice))

      actions.ensure_holy_water

      expect(planned_steps).to eq(%i[clean_altar tamsine])
      expect(DRCI).not_to have_received(:get_item?)
      expect(DRCI).not_to have_received(:inside?)
      expect(DRCI).not_to have_received(:put_away_item?)
    end

    it 'lets a step go ahead with no GET, TAP or PUT before it' do
      feed_shows(chalice, feed_item('80041', 'some holy water', parent: chalice))

      expect(actions.holy_water_ready?('the clean_altar ritual')).to be(true)

      expect(DRCI).not_to have_received(:get_item?)
      expect(DRCI).not_to have_received(:inside?)
      expect(DRCI).not_to have_received(:put_away_item?)
    end

    it 'skips a step, with no TAP, when the holder holds plain water' do
      feed_shows(chalice, feed_item('80041', 'some water', parent: chalice))

      expect(actions.holy_water_ready?('the clean_altar ritual')).to be(false)

      expect(DRC).to have_received(:message).with('Theurgy: skipping the clean_altar ritual: your chalice (water_holder) has no holy water.')
      expect(DRCI).not_to have_received(:get_item?)
      expect(DRCI).not_to have_received(:inside?)
    end

    it 'skips a step, with no TAP, when the holder is empty' do
      feed_shows(chalice)

      expect(actions.holy_water_ready?('the clean_altar ritual')).to be(false)

      expect(DRCI).not_to have_received(:get_item?)
      expect(DRCI).not_to have_received(:inside?)
    end

    it 'drops the holy water steps at startup, with no GET or TAP, when the holder is empty and the town has no holy water' do
      actions.instance_variable_set(:@hometown, 'Aesry')
      feed_shows(chalice)

      actions.ensure_holy_water

      expect(planned_steps).to eq([])
      expect(DRCI).not_to have_received(:get_item?)
      expect(DRCI).not_to have_received(:inside?)
    end

    it 'drops the holy water steps at startup, with no GET, when the read lists no holder in the pack' do
      feed_shows

      actions.ensure_holy_water

      expect(planned_steps).to eq([])
      expect(DRCI).not_to have_received(:get_item?)
      expect(DRC).to have_received(:message).with(
        'Theurgy: skipping the steps that need holy water (clean_altar, Tamsine commune): ' \
        "you have no chalice in your traveler's pack (theurgy_supply_container)."
      )
    end

    it 'gets the holder that holds holy water when the read lists an empty one first' do
      holy = feed_item('80042', 'a crystal chalice', parent: pack)
      feed_shows(chalice, holy, feed_item('80043', 'some holy water', parent: holy))

      expect(actions.holy_water?('the clean_altar ritual')).to be(true)
      expect(actions.with_water_holder('the clean_altar ritual') { true }).to be(true)

      expect(DRCI).to have_received(:get_item?).with('#80042')
      expect(DRCI).not_to have_received(:get_item?).with('#80040')
    end

    describe 'after a refill this run' do
      before do
        actions.instance_variable_set(:@data, { 'holy_water' => { 'id' => 9, 'noun' => 'basin' } })
        allow(DRCT).to receive(:walk_to).and_return(true)
        feed_shows(chalice)
      end

      # "You fill your chalice with some water." / "There is no more room
      # in the chalice for some water." (game logs, 2023).
      def fill_replies(*lines)
        allow(DRC).to receive(:bput).with('fill chalice with water from basin', any_args).and_return(*lines)
      end

      it 'knows the holder holds holy water, with no new read and no TAP' do
        fill_replies('You fill', 'There is no more room')

        actions.refill_holy_water

        expect(actions.holy_water_ready?('the clean_altar ritual')).to be(true)
        expect(DRCI).not_to have_received(:inside?)
        expect(DRCI).to have_received(:get_item?).with('#80040').once
      end

      it 'counts the holder empty, with no TAP, when the first FILL finds no room' do
        fill_replies('There is no more room')

        actions.refill_holy_water

        expect(actions.holy_water_ready?('the clean_altar ritual')).to be(false)
        expect(DRCI).not_to have_received(:inside?)
      end

      # A FILL with no reply may still have filled the holder, so the record
      # can't say: one TAP decides, and holy water found is kept for the run.
      it 'taps once after a FILL that got no reply, and keeps the holy water it finds' do
        fill_replies('')
        allow(DRCI).to receive(:inside?).with('holy water', 'chalice').and_return(true)

        actions.refill_holy_water

        expect(actions.holy_water_ready?('the clean_altar ritual')).to be(true)
        expect(actions.holy_water_ready?('the sirese_seed ritual')).to be(true)
        expect(DRCI).to have_received(:inside?).with('holy water', 'chalice').once
      end

      it 'counts the holder empty when the TAP after a FILL that got no reply finds none' do
        fill_replies('')
        allow(DRCI).to receive(:inside?).with('holy water', 'chalice').and_return(false)

        actions.refill_holy_water

        expect(actions.holy_water_ready?('the clean_altar ritual')).to be(false)
        expect(DRCI).to have_received(:inside?).with('holy water', 'chalice').once
      end
    end

    it 'still taps for holy water after a refill when there is no read' do
      actions.refilled_holder = 'chalice'

      actions.holy_water_ready?('the clean_altar ritual')

      expect(DRCI).to have_received(:inside?).with('holy water', 'chalice')
    end

    it 'gets the holder, taps for holy water and puts it back when there is no read' do
      actions.holy_water_ready?('the clean_altar ritual')

      expect(DRCI).to have_received(:get_item?).with('chalice', '#70001')
      expect(DRCI).to have_received(:inside?).with('holy water', 'chalice')
      expect(DRCI).to have_received(:put_away_item?).with('chalice', '#70001')
    end

    it 'taps for holy water when the read shows the supply container closed' do
      closed = double("feed a scuffed traveler's pack", id: '70001', long: "a scuffed traveler's pack",
                                                         name: "a scuffed traveler's pack", noun: 'pack', relation: 'worn',
                                                         parent_item: nil, container?: true, closed?: true, opaque?: false,
                                                         in_selector: nil, worn?: true, held?: false)
      snapshot = double('feed snapshot', all: [closed], worn: [closed])
      allow(snapshot).to receive(:[]) { |id| id.to_s == '70001' ? closed : nil }
      actions.instance_variable_set(:@snapshot, snapshot)

      actions.holy_water_ready?('the clean_altar ritual')

      expect(DRCI).to have_received(:inside?).with('holy water', 'chalice')
    end
  end

  describe 'flint at hand' do
    it 'counts flint this run bought as at hand, with no TAP' do
      feed_shows
      bought('90001', 'flint')

      expect(actions.at_hand?('flint')).to be(true)

      expect(DRCI).not_to have_received(:exists?)
    end

    it 'counts flint the read shows worn as at hand, with no TAP' do
      feed_shows(feed_item('80006', 'a piece of black flint', parent: nil))

      expect(actions.at_hand?('flint')).to be(true)

      expect(DRCI).not_to have_received(:exists?)
    end

    it 'counts no flint, with no TAP, when neither the read nor this run has any' do
      feed_shows

      expect(actions.at_hand?('flint')).to be(false)

      expect(DRCI).not_to have_received(:exists?)
    end

    it 'asks DRCI.exists? when there is no read' do
      actions.at_hand?('flint')

      expect(DRCI).to have_received(:exists?).with('flint')
    end
  end

  describe 'a supply in the supply container' do
    it 'counts holy oil this run bought as there, with no TAP' do
      feed_shows
      bought('90002', 'holy oil')

      expect(actions.in_supply_container?('holy oil', without: 'Bless')).to be(true)

      expect(DRCI).not_to have_received(:inside?)
    end

    it 'counts none, with no TAP, when neither the read nor this run has any, even with the spell unknown' do
      feed_shows

      expect(actions.in_supply_container?('holy oil', without: 'Bless')).to be(false)

      expect(DRCI).not_to have_received(:inside?)
    end

    it 'counts none once the step used the bought holy oil up' do
      feed_shows
      bought('90002', 'holy oil')
      allow(DRCI).to receive(:put_away_item?).with('#90002', '#70001').and_return(false)

      actions.put_supply_back('#90002', 'holy oil', 'the Kertigen commune', may_be_used_up: true)

      expect(actions.in_supply_container?('holy oil', without: 'Bless')).to be(false)
      expect(DRCI).not_to have_received(:inside?)
    end

    describe 'oil bought and blessed this run' do
      before do
        feed_shows
        DRSpells._set_known_spells({ 'Bless' => true })
        allow(actions).to receive(:buy_single_supply).and_return(true)
        allow(DRCI).to receive(:id_into_hand) do |**_opts, &purchase|
          purchase.call
          '90004'
        end
      end

      def buy_oil
        actions.buy_into_hand({ name: 'oil' }, { 'id' => 11_609, 'needs_bless' => true })
      end

      it 'counts as holy oil in the supply container, with no TAP, when the Bless went off' do
        allow(actions).to receive(:cast_bless).and_return(true)
        buy_oil

        expect(actions.in_supply_container?('holy oil', without: 'Bless')).to be(true)

        expect(DRCI).not_to have_received(:inside?)
      end

      it 'does not count as holy oil when the Bless failed' do
        allow(actions).to receive(:cast_bless).and_return(false)
        buy_oil

        expect(actions.in_supply_container?('holy oil', without: 'Bless')).to be(false)

        expect(DRCI).not_to have_received(:inside?)
      end

      it 'counts as oil for the recheck before the Kertigen commune, with no COUNT' do
        allow(actions).to receive(:cast_bless).and_return(false)
        allow(DRCI).to receive(:count_item_parts)
        buy_oil

        expect(actions.item_used_up?({ name: 'oil', stackable: true })).to be(false)

        expect(DRCI).not_to have_received(:count_item_parts)
      end
    end

    it 'counts a commune item used up, with no COUNT, when neither the read nor this run has any' do
      feed_shows
      allow(DRCI).to receive(:count_items_in_container)

      expect(actions.item_used_up?({ name: 'taffelberries' })).to be(true)

      expect(DRCI).not_to have_received(:count_items_in_container)
    end

    it 'counts a commune item by name, twice, when there is no read' do
      allow(DRCI).to receive(:count_items_in_container).and_return(0)

      expect(actions.item_used_up?({ name: 'taffelberries' })).to be(true)

      expect(DRCI).to have_received(:count_items_in_container).with('taffelberries', "traveler's pack").twice
    end

    it 'taps twice, with no read, before a miss counts with the spell unknown' do
      actions.in_supply_container?('holy oil', without: 'Bless')

      expect(DRCI).to have_received(:inside?).with('holy oil', '#70001').twice
    end

    it 'gets the bought supply by its id, and sends no GET by name' do
      feed_shows
      bought('90002', 'holy oil')

      expect(actions.fetch_supply('holy oil')).to eq('#90002')

      expect(DRCI).to have_received(:get_item?).with('#90002')
      expect(DRCI).not_to have_received(:get_item?).with('holy oil', anything)
    end

    it 'sends no GET at all when neither the read nor this run has the supply' do
      feed_shows

      expect(actions.fetch_supply('holy oil')).to be_nil

      expect(DRCI).not_to have_received(:get_item?)
    end

    it 'gets by name a supply this run bought with no id from the hand' do
      feed_shows
      actions.took_out('holy oil', 'holy oil')

      actions.fetch_supply('holy oil')

      expect(DRCI).to have_received(:get_item?).with('holy oil', '#70001')
    end

    it 'gets by name when there is no read' do
      actions.fetch_supply('holy oil')

      expect(DRCI).to have_received(:get_item?).with('holy oil', '#70001')
    end
  end

  describe '#embarass_myself' do
    before { allow(actions).to receive(:safe_walk_to).and_return(true) }

    it 'skips the ritual, with no TAP and no walk, when the read lists no golden parchment' do
      feed_shows

      expect(actions.embarass_myself).to be(false)

      expect(DRCI).not_to have_received(:inside?)
      expect(actions).not_to have_received(:safe_walk_to)
      expect(DRC).to have_received(:message).with(
        "Theurgy: skipping the embarass_myself ritual: you have no golden parchment in your traveler's pack (theurgy_supply_container)."
      )
    end

    it 'taps for the parchment when there is no read' do
      actions.embarass_myself

      expect(DRCI).to have_received(:inside?).with('golden parchment', '#70001')
    end
  end

  describe 'a stack a COMBINE merged away' do
    it 'is recorded gone, so no later get tries it' do
      feed_shows(feed_item('80009', 'some incense', parent: pack))
      $right_hand = 'some incense'
      $hand_item_ids = { right: ['some incense', '90001'] }

      actions.merged_away(['#90001', '#80009'])

      expect(actions.gone_ids).to eq(['80009'])
      expect(actions.supply_ids('incense')).to eq([])
    end
  end

  describe 'what this run records, kept right' do
    # Which id a merged stack keeps isn't known, so the case where it gets
    # a new one is covered. Blessed oil is "holy oil" in hand, as
    # commune_kertigen reads it.
    it 'counts holy oil merged into a new id by a COMBINE as holy oil, with no TAP' do
      feed_shows(feed_item('80050', 'some holy oil', parent: pack))
      item = { name: 'oil', stackable: true, parts: 5, count: 5 }
      allow(actions).to receive(:fetch_stack).and_return('#80050')
      allow(actions).to receive(:hands_full?).and_return(false)
      allow(actions).to receive(:put_back).and_return(true)
      allow(DRC).to receive(:bput).with('combine oil with oil', any_args).and_return('You combine')
      allow(DRCI).to receive(:held_id).and_return('90099')
      allow(DRCI).to receive(:held_ids).and_return(['90099'])
      allow(DRCI).to receive(:in_hands?).and_call_original
      allow(DRCI).to receive(:in_hands?).with('holy oil').and_return(true)

      actions.stow_bought(item, '#90004')

      expect(actions.in_supply_container?('holy oil', without: 'Bless')).to be(true)
      expect(DRCI).not_to have_received(:inside?)
    end

    it 'keeps a blessed stack blessed when it is got again, for a COMBINE' do
      feed_shows
      DRSpells._set_known_spells({ 'Bless' => true })
      allow(actions).to receive(:buy_single_supply).and_return(true)
      allow(actions).to receive(:cast_bless).and_return(true)
      allow(DRCI).to receive(:id_into_hand) do |**_opts, &purchase|
        purchase.call
        '90004'
      end
      actions.buy_into_hand({ name: 'oil' }, { 'id' => 11_609, 'needs_bless' => true })

      actions.took_out('#90004', 'oil')

      expect(actions.in_supply_container?('holy oil', without: 'Bless')).to be(true)
    end

    # When the hand gives no id, the purchase is recorded by name.
    it 'counts a supply bought with no id as there, so the commune is not dropped' do
      feed_shows
      allow(DRCI).to receive(:count_items_in_container)
      actions.took_out('taffelberries', 'taffelberries')

      expect(actions.item_used_up?({ name: 'taffelberries' })).to be(false)
      expect(DRCI).not_to have_received(:count_items_in_container)
    end

    describe 'a PUT back that fails with the item in no hand' do
      before do
        feed_shows
        allow(actions).to receive(:put_supply).and_return(false)
        allow(DRCI).to receive(:in_hands?).and_return(false)
      end

      it 'keeps the item when a TAP by id still finds it (the PUT worked, its reply was lost)' do
        allow(DRCI).to receive(:exists?).with('#90004').and_return(true)

        actions.put_supply_back('#90004', 'oil', 'the Kertigen commune', may_be_used_up: true)

        expect(actions.gone_ids).not_to include('90004')
        expect(DRCI).to have_received(:exists?).with('#90004').once
      end

      it 'records it used up when the TAP by id finds none' do
        allow(DRCI).to receive(:exists?).with('#90004').and_return(false)

        actions.put_supply_back('#90004', 'oil', 'the Kertigen commune', may_be_used_up: true)

        expect(actions.gone_ids).to include('90004')
      end
    end

    # With no read, a burnt stack whose GET failed, or a second one, may
    # still be in the pack: a later GET of the incense by name could take it.
    it 'taps again for burnt incense, with no read, after the burnt stack could not be got' do
      allow(DRCI).to receive(:inside?).with('burnt incense', anything).and_return(true)
      allow(actions).to receive(:get_burnt_incense).and_return(nil)

      actions.throw_away_burnt_incense({ name: 'incense', count: 3 })

      expect(actions.burnt_incense_in_supply?).to be(true)
      expect(DRCI).to have_received(:inside?).with('burnt incense', anything).twice
    end
  end
end
