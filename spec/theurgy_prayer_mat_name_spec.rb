# frozen_string_literal: true

require 'ostruct'
require 'yaml'

load_lic_class('theurgy.lic', 'TheurgyActions')

# Issue #8662: with theurgy_use_prayer_mat on and prayer_mat blank (unset
# in profiles/base.yaml, '' or spaces), the plan followed the altar path and
# the mat rituals walked to the town altar (Crossing 11690) with no word;
# spaces alone counted as a mat name and would have sent "unroll    ". Now
# the run stays in mat mode: the altar-only rituals stay unplanned, and the
# mat rituals are dropped at startup, before any travel, with one message
# that says to set prayer_mat. With the switch off the altar is used as
# before. No game line is involved: this is startup planning only.
RSpec.describe TheurgyActions, 'with theurgy_use_prayer_mat on and prayer_mat blank' do
  let(:settings) do
    OpenStruct.new(hometown: 'Crossing', theurgy_supply_container: "traveler's pack", water_holder: 'chalice',
                   immortal_aspect: 'ox', theurgy_blacklist: [], theurgy_whitelist: [], communes: [],
                   theurgy_supply_levels: {}, tithe: false,
                   theurgy_use_prayer_mat: true, theurgy_prayer_mat_room: 1900)
  end

  let(:messages) { [] }

  let(:skip_line) do
    'Theurgy: skipping the prayer mat rituals (kiss_altar, dance, incense, wine) for this run: ' \
      'theurgy_use_prayer_mat is on, but prayer_mat is not set. ' \
      "Set prayer_mat to your mat's name (e.g. \"prayer_mat: prayer mat\"), " \
      'or turn theurgy_use_prayer_mat off to do these rituals at the altar.'
  end

  before do
    $test_data.theurgy = YAML.unsafe_load_file(File.expand_path('../data/base-theurgy.yaml', __dir__))
    DRStats.circle = 20
    DRSkill._set_rank('Engineering', 50)
    DRSpells._set_known_spells({ 'Bless' => true })
    allow(DRC).to receive(:message) { |text| messages << text }
    allow(DRCI).to receive(:count_items).and_return(0)
    allow(DRCI).to receive(:count_items_in_container).and_return(0)
    allow(DRCI).to receive(:count_item_parts).and_return(0)
    allow(DRCI).to receive(:wearing?).and_return(false)
    allow(DRCI).to receive(:exists?).and_return(true)
    allow(DRCT).to receive(:walk_to).and_return(true)
  end

  def planned(actions)
    actions.instance_variable_get(:@rituals).map { |r| r[:method] }
  end

  [nil, '', '   '].each do |blank|
    context "when prayer_mat is #{blank.inspect}" do
      before { settings.prayer_mat = blank }

      it 'drops the mat rituals at startup and says once to set prayer_mat' do
        actions = described_class.new(settings)

        expect(planned(actions)).not_to include(*described_class::MAT_RITUALS)
        expect(messages.grep(/prayer mat rituals/)).to eq([skip_line])
      end

      it 'plans no altar-only ritual, as theurgy_use_prayer_mat is on' do
        actions = described_class.new(settings)

        expect(planned(actions)).not_to include(:meditate_bead, :clean_altar, :recite_prayer)
      end

      it 'drops the supplies only the mat rituals use, so none is bought' do
        actions = described_class.new(settings)

        expect(actions.instance_variable_get(:@item_info).keys).not_to include('incense', 'wine', 'flint')
      end

      it 'keeps no mat name, so nothing can send UNROLL with a blank name' do
        actions = described_class.new(settings)

        expect(actions.instance_variable_get(:@prayer_mat)).to be_nil
      end
    end
  end

  it 'says to set prayer_mat in a town with no altar too, where the mat rituals needed the mat' do
    settings.hometown = 'Throne City'
    settings.prayer_mat = nil

    actions = described_class.new(settings)

    expect(planned(actions)).not_to include(*described_class::MAT_RITUALS)
    expect(messages.grep(/prayer mat rituals/)).to eq([skip_line])
  end

  it 'names only the unset prayer_mat when theurgy_prayer_mat_room is unset as well' do
    settings.prayer_mat = ''
    settings.theurgy_prayer_mat_room = nil

    described_class.new(settings)

    expect(messages.grep(/prayer mat rituals/)).to eq([skip_line])
    expect(messages.grep(/theurgy_prayer_mat_room/)).to be_empty
  end

  it 'names the altar-only rituals theurgy_whitelist asks for as not planned, with the usual reason' do
    settings.prayer_mat = nil
    settings.theurgy_whitelist = %w[pray_badge clean_altar recite_prayer kiss_altar]

    described_class.new(settings)

    expect(messages.grep(/not planned this run/)).to eq(
      ['Theurgy: these steps theurgy_whitelist or communes names are not planned this run. ' \
       'clean_altar: is done only at the altar, and theurgy_use_prayer_mat is on; ' \
       'recite_prayer: is done only at the altar, and theurgy_use_prayer_mat is on.']
    )
    expect(messages.grep(/prayer mat rituals \(kiss_altar\)/).size).to eq(1)
  end

  it 'says nothing of the mat when no mat ritual is planned' do
    settings.prayer_mat = nil
    settings.theurgy_whitelist = %w[pray_badge]

    described_class.new(settings)

    expect(messages.grep(/prayer_mat/)).to be_empty
  end

  it 'uses a mat name padded with spaces as the name without them' do
    settings.prayer_mat = '  prayer mat  '

    actions = described_class.new(settings)

    expect(actions.instance_variable_get(:@prayer_mat)).to eq('prayer mat')
    expect(planned(actions)).to include(*described_class::MAT_RITUALS)
    expect(messages.grep(/prayer mat rituals/)).to be_empty
  end

  [nil, '', '   '].each do |blank|
    it "plans the altar rituals as before when theurgy_use_prayer_mat is off and prayer_mat is #{blank.inspect}" do
      settings.theurgy_use_prayer_mat = false
      settings.prayer_mat = blank

      actions = described_class.new(settings)

      expect(planned(actions)).to include(:clean_altar, :recite_prayer, *described_class::MAT_RITUALS)
      expect(messages.grep(/prayer_mat|prayer mat/)).to be_empty
    end
  end

  it 'walks to the Crossing altar for a mat ritual when theurgy_use_prayer_mat is off' do
    settings.theurgy_use_prayer_mat = false
    settings.prayer_mat = nil

    actions = described_class.new(settings)

    expect(actions.walk_to_altar_or_prayer_mat(:kiss_altar)).to be(true)
    expect(DRCT).to have_received(:walk_to).with(11_690)
  end

  # The gate clauses must agree with the plan in the blank case too (see
  # 'the gate clauses agree with the plan' in theurgy_observability_spec.rb).
  ['Crossing', 'Shard', 'Throne City', 'Leth Deriel'].each do |town|
    it "keeps the gate clauses in step with the plan in #{town}" do
      actions = described_class.allocate
      actions.instance_variable_set(:@settings, OpenStruct.new(tithe: false))
      actions.instance_variable_set(:@hometown, town)
      actions.instance_variable_set(:@data, $test_data.theurgy[town] || {})
      actions.instance_variable_set(:@immortal_aspect, 'ox')
      actions.instance_variable_set(:@prayer_mat, nil)
      actions.instance_variable_set(:@prayer_mat_unnamed, true)

      rituals = actions.all_rituals.map { |r| r[:method] }

      described_class::RITUALS.each do |method|
        expect(actions.ritual_gate_clauses(method).empty?).to eq(rituals.include?(method)), method.to_s
      end
      expect(rituals).to include(*described_class::MAT_RITUALS)
      expect(rituals).not_to include(:meditate_bead, :clean_altar, :recite_prayer)
    end
  end
end
