# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

load_lic_class('smelt-deeds.lic', 'SmeltDeeds')

RSpec.describe SmeltDeeds do
  # A setup yaml can inherit a hometown far from where the character crafts
  # (hometown Shard, force_crafting_town Crossing): the crucible must be found in
  # the crafting town, or the run walks to the hometown's forging society.
  describe '#smelt crucible town' do
    let(:smelter) { SmeltDeeds.allocate }
    let(:settings) { OpenStruct.new(hometown: 'Shard', force_crafting_town: 'Crossing', adjustable_tongs: true) }

    before do
      $test_settings = settings
      allow(DRCI).to receive(:exists?).and_return(true)
      allow(DRCC).to receive(:crafting_hometown).with(settings).and_return('Crossing')
      allow(DRCC).to receive(:find_empty_crucible)
      allow(smelter).to receive(:prepare_crucible)
      allow(DRC).to receive(:wait_for_script_to_complete)
      allow(smelter).to receive(:packet?).and_return(false)
    end

    it 'looks for an empty crucible in the crafting town DRCC picks, not the hometown' do
      smelter.smelt('kadepa')

      expect(DRCC).to have_received(:find_empty_crucible).with('Crossing')
      expect(DRCC).not_to have_received(:find_empty_crucible).with('Shard')
    end

    it 'stops before walking anywhere when a smelting tool is missing' do
      allow(DRCI).to receive(:exists?).with('tongs').and_return(false)

      expect { smelter.smelt('kadepa') }.to raise_error(SystemExit)
      expect(DRCC).not_to have_received(:find_empty_crucible)
    end
  end
end
