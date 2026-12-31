# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

load_lic_class('carve.lic', 'Carve')

RSpec.describe Carve do
  # Instantiate without running initialize, setting only what carve_item reads.
  let(:carve) do
    instance = Carve.allocate
    {
      chapter: 2, recipe_name: 'a bone bead', material: 'deer', type: 'stack', noun: 'bead',
      bag: 'backpack', bag_items: [], belt: nil, main_tool: 'bone saw', training_spells: [],
      settings: OpenStruct.new(crafting_training_spells: [], master_crafting_book: nil)
    }.each { |k, v| instance.instance_variable_set(:"@#{k}", v) }
    instance
  end

  let(:unlisted) { "carve: 'a bone bead' isn't in chapter 2 of the book. Stopping before anything is made." }

  before do
    allow(DRCA).to receive(:crafting_magic_routine)
    allow(DRCC).to receive(:get_crafting_item)
    allow(DRCC).to receive(:stow_crafting_item)
    allow(DRSkill).to receive(:getrank).and_return(100)
    allow(DRC).to receive(:bput).and_return('You get')
    allow(Lich::Messaging).to receive(:msg)
    allow(carve).to receive(:echo)
    allow(carve).to receive(:carve)
    allow(carve).to receive(:exit) { |status = 0| raise SystemExit.new(status) }
  end

  # Runs carve_item and returns the exit status, or nil when it carried on.
  def stop_status
    carve.send(:carve_item)
    nil
  rescue SystemExit => e
    e.status
  end

  # Since lich-5 #2753, find_recipe2 returns nil, without studying, when the
  # chapter doesn't list the recipe. Carving on would work a recipe that was
  # never studied, so the run stops with status 1 before the tool or the
  # material comes out.
  describe '#carve_item when the chapter does not list the recipe' do
    before { allow(DRCC).to receive(:find_recipe2).and_return(nil) }

    context 'with the basic carving book' do
      it 'puts the book away, then stops with status 1 and says why' do
        order = []
        allow(DRCC).to receive(:stow_crafting_item).with('book', 'backpack', nil) { order << :book_stowed }
        allow(Lich::Messaging).to receive(:msg).with('bold', unlisted) { order << :said }
        allow(carve).to receive(:exit) { |status = 0| order << [:exit, status]; raise SystemExit.new(status) }

        expect(stop_status).to eq(1)
        expect(order).to eq([:book_stowed, :said, [:exit, 1]])
      end

      it 'takes out neither the tool nor the material, and carves nothing' do
        expect(DRCC).not_to receive(:get_crafting_item).with('bone saw', any_args)
        expect(DRC).not_to receive(:bput).with('get my deer stack', any_args)
        expect(carve).not_to receive(:carve)

        expect(stop_status).to eq(1)
      end

      it 'releases the training magic' do
        carve.instance_variable_set(:@training_spells, ['Stellar Collector'])
        expect(DRC).to receive(:bput).with('release spell', any_args)
        expect(DRC).to receive(:bput).with('release mana', any_args)
        expect(DRC).to receive(:bput).with('release symb', any_args)

        expect(stop_status).to eq(1)
      end
    end

    context 'with a master crafting book' do
      before { carve.instance_variable_set(:@settings, OpenStruct.new(crafting_training_spells: [], master_crafting_book: 'master book')) }

      it 'stops with status 1 and gets or stows no basic book' do
        expect(DRCC).to receive(:find_recipe2).with(2, 'a bone bead', 'master book', 'carving').and_return(nil)
        expect(DRCC).not_to receive(:get_crafting_item).with('carving book', any_args)
        expect(DRCC).not_to receive(:stow_crafting_item).with('book', any_args)
        expect(Lich::Messaging).to receive(:msg).with('bold', unlisted)

        expect(stop_status).to eq(1)
      end
    end
  end

  describe '#carve_item when the recipe is studied' do
    # An empty reply is a bput timeout on the study, not an unlisted recipe:
    # find_recipe2 says nothing about it, so carve goes on as before.
    ['Roundtime: 10 sec.', ''].each do |reply|
      it "stows the book and carves after #{reply.inspect}" do
        allow(DRCC).to receive(:find_recipe2).with(2, 'a bone bead').and_return(reply)
        expect(DRCC).to receive(:stow_crafting_item).with('book', 'backpack', nil)
        expect(Lich::Messaging).not_to receive(:msg).with('bold', unlisted)
        expect(carve).to receive(:carve).with('cut my stack with my bone saw')

        expect(stop_status).to be_nil
      end
    end
  end
end
