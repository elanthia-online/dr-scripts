# frozen_string_literal: true

require 'ostruct'
require 'yaml'

load_lic_class('theurgy.lic', 'TheurgyActions')

# carve-bead forages its limb in the town's limb foraging room and stops
# when base-theurgy.yaml names none (#8671), so theurgy plans carve_bead
# only in a town that has one, and says so when the whitelist asks for it
# elsewhere. Town data is the real base-theurgy.yaml.
RSpec.describe TheurgyActions, 'planning carve_bead by the limb foraging room' do
  let(:settings) do
    OpenStruct.new(hometown: 'Crossing', theurgy_supply_container: "traveler's pack", water_holder: 'chalice',
                   immortal_aspect: 'ox', theurgy_blacklist: [], theurgy_whitelist: %w[carve_bead], communes: [],
                   theurgy_supply_levels: {}, tithe: false)
  end
  let(:lines) { [] }

  before do
    $test_data.theurgy = YAML.unsafe_load_file(File.expand_path('../data/base-theurgy.yaml', __dir__))
    DRStats.circle = 20
    DRSkill._set_rank('Engineering', 200)
    DRSkill._set_rank('Outdoorsmanship', 50)
    DRSpells._set_known_spells({ 'Bless' => true })
    allow(DRC).to receive(:message) { |text| lines << text }
    allow(DRCI).to receive(:count_items).and_return(0)
    allow(DRCI).to receive(:count_items_in_container).and_return(0)
    allow(DRCI).to receive(:count_item_parts).and_return(0)
    allow(DRCI).to receive(:wearing?).and_return(false)
  end

  def planned_rituals(actions)
    actions.instance_variable_get(:@rituals).map { |r| r[:method] }
  end

  %w[Crossing Shard].each do |town|
    it "plans carve_bead in #{town}, which has a limb foraging room" do
      settings.hometown = town

      actions = described_class.new(settings)

      expect(planned_rituals(actions)).to eq(%i[carve_bead])
      expect(lines.grep(/not planned this run/)).to be_empty
    end
  end

  it 'does not plan carve_bead in Riverhaven, and says it needs a limb foraging room there' do
    settings.hometown = 'Riverhaven'

    actions = described_class.new(settings)

    expect(planned_rituals(actions)).to be_empty
    expect(lines.grep(/not planned this run/)).to eq(
      ['Theurgy: these steps theurgy_whitelist or communes names are not planned this run. ' \
       'carve_bead: base-theurgy.yaml names no limb foraging room for Riverhaven.']
    )
  end

  it 'names the town theurgy_town picks when it has no limb foraging room' do
    settings.theurgy_town = 'Fang Cove'

    actions = described_class.new(settings)

    expect(planned_rituals(actions)).to be_empty
    expect(lines.grep(/not planned this run/).first).to end_with(
      'carve_bead: base-theurgy.yaml names no limb foraging room for Fang Cove.'
    )
  end
end
