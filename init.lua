--[[
Copyright (C) 2026 duckthing

This software is provided 'as-is', without any express or implied
warranty.  In no event will the authors be held liable for any damages
arising from the use of this software.

Permission is granted to anyone to use this software for any purpose,
including commercial applications, and to alter it and redistribute it
freely, subject to the following restrictions:

1. The origin of this software must not be misrepresented; you must not
   claim that you wrote the original software. If you use this software
   in a product, an acknowledgment in the product documentation would be
   appreciated but is not required.
2. Altered source versions must be plainly marked as such, and must not be
   misrepresented as being the original software.
3. This notice may not be removed or altered from any source distribution.
]]

local ADORE_PATH = ADORE_PATH or "adore"

---@type Adore.Loader
local Loader = require(ADORE_PATH..".loader")
---@type Adore.AssetCollection
local AssetCollection = require(ADORE_PATH..".loader.assetcollection")
local TextureLoader = Loader.getCollection("TextureLoader")
local SheetLoader = Loader.getCollection("SheetLoader")

local ffi
local StringBuffer

if pcall(require, "ffi") then
	-- Running with ffi and the string buffer
	-- If not, see the README for working around this
	ffi = require "ffi"
	StringBuffer = require "string.buffer"
end

---@class WgfLoader.CacheInfo: Adore.Loader.CacheInfo
---@field quadInfo {[integer]: integer[]} # A map of frames to their quad regions
---@field width integer
---@field height integer
---@field WGF_LOADER_VERSION integer # The version of the sprite loader used, in case of compatibility issues

---Loads images in `.wgf` files from Weaver's `v2025` format.
---Called automatically by `TextureLoader`, do not use this directly.
---@class WgfLoader: Adore.AssetCollection
---@field get fun(self: WgfLoader, path: string): TextureSource, AssetID
local WgfLoader = AssetCollection:extend()
WgfLoader.TYPE = "WgfLoader"
---@type AtlasLoader.Manifest.Cache
WgfLoader.CACHE_OPTIONS = {
	checkMode = "onChange",
}
local WGF_LOADER_VERSION = 1

local function tohex(str)
	return (str:gsub('.', function (c)
		return string.format('%02X', string.byte(c))
	end))
end

local STRING_MAGIC_NUMBER = (("3EA7E400"):gsub('..', function (cc)
	return string.char(tonumber(cc, 16))
end))

---@param dest love.ImageData
---@param source love.ImageData
---@param dx integer
---@param dy integer
---@param sx integer
---@param sy integer
---@param sw integer
---@param sh integer
---@return integer
---@return integer
---@return integer
---@return integer
---@return integer
---@return integer
local function normalizeParams(dest, source, dx, dy, sx, sy, sw, sh)
	-- Ported from Love2D's source
	local dstW, dstH = dest:getDimensions()
	local srcW, srcH = source:getDimensions()
	if (dx < 0) then
			sw = sw + dx
			sx = sx - dx
			dx = 0
	end
	if (dy < 0) then
		sh = sh + dy
		sy = sy - dy
		dy = 0
	end
	if (sx < 0) then
		sw = sw + sx
		dx = dx - sx
		sx = 0
	end
	if (sy < 0) then
		sh = sh + sy
		dy = dy - sy
		sy = 0
	end
	if (dx + sw > dstW) then
		sw = dstW - dx
	end

	if (dy + sh > dstH) then
		sh = dstH - dy
	end

	if (sx + sw > srcW) then
		sw = srcW - sx
	end

	if (sy + sh > srcH) then
		sh = srcH - sy
	end
	return dx, dy, sx, sy, sw, sh
end

---Modifies 'target' with 'other' through normal alpha blending
---@param target love.ImageData
---@param other love.ImageData
---@param dx integer
---@param dy integer
---@param sx integer
---@param sy integer
---@param w integer
---@param h integer
local function alphaBlend(target, other, dx, dy, sx, sy, w, h)
	local targetFFI = ffi.cast("uint8_t*", target:getFFIPointer())
	local otherFFI = ffi.cast("uint8_t*", other:getFFIPointer())

	local tw, _ = target:getDimensions()
	local ow, _ = other:getDimensions()

	dx, dy, sx, sy, w, h = normalizeParams(target, other, dx, dy, sx, sy, w, h)

	for j = 0, h - 1 do
		local ty = (dy + j) * tw
		local oy = (sy + j) * ow
		for i = 0, w - 1 do
			local tx = dx + i
			local ox = sx + i
			local tIndex = (ty + tx) * 4
			local oIndex = (oy + ox) * 4

			-- TODO: Make operations not use floats
			local otherA = otherFFI[oIndex + 3]
			if otherA == 255 then
				-- Simple copy
				targetFFI[tIndex    ] = otherFFI[oIndex    ]
				targetFFI[tIndex + 1] = otherFFI[oIndex + 1]
				targetFFI[tIndex + 2] = otherFFI[oIndex + 2]
				targetFFI[tIndex + 3] = otherA
			elseif otherA ~= 0 then
				-- Blend two colors together
				local dA = otherFFI[oIndex + 3] / 255 -- the buffer alpha (1 / 255)
				targetFFI[tIndex    ] = targetFFI[tIndex    ] * (1 - dA) + otherFFI[oIndex    ] * dA
				targetFFI[tIndex + 1] = targetFFI[tIndex + 1] * (1 - dA) + otherFFI[oIndex + 1] * dA
				targetFFI[tIndex + 2] = targetFFI[tIndex + 2] * (1 - dA) + otherFFI[oIndex + 2] * dA
				targetFFI[tIndex + 3] = targetFFI[tIndex + 3] * (1 - dA) + otherA               * dA
			end
		end
	end
end

local deserializeSpriteFromWGF

---Deserializes the whole WGF file and returns the sprite
---@param file love.File
---@return boolean success
---@return love.Image[] | string bufferOrMessage
local function deserializeWGF(file)
	do
		-- Check magic number
		local contents, _ = file:read(#STRING_MAGIC_NUMBER)
		if contents ~= STRING_MAGIC_NUMBER then
			file:close()
			print(contents, "~=", STRING_MAGIC_NUMBER)
			return false, "Invalid WGF (magic number does not match)"
		end
	end

	local buf = StringBuffer.new()

	---@type table
	local headerTable
	do
		-- Get the length of the header, and read it
		local lengthHex = file:read(4)
		local length = tonumber(tohex(lengthHex), 16)
		local headerBytes, readLength = file:read("data", length)
		---@cast headerBytes love.FileData

		buf:putcdata(ffi.cast("uint8_t*", headerBytes:getFFIPointer()), readLength)
		headerTable = buf:decode()
	end

	if type(headerTable) ~= "table" then
		return false, ("Header was an unexpected type (%s)"):format(type(headerTable))
	end

	local resourceType = headerTable.type
	if resourceType ~= "Sprite" then
		file:close()
		return false, ("Resource type '%s' was not found; did you forget to enable a plugin?"):format(resourceType)
	end

	-- Read the rest of the file, and let the ResourceType handle it
	local container, containerSize = file:read("data")
	---@cast container love.FileData
	local containerPointer = ffi.cast("uint8_t*", container:getFFIPointer())
	buf:putcdata(containerPointer, containerSize)

	local frames, err = deserializeSpriteFromWGF(headerTable, buf)
	file:close()

	if frames then
		return true, frames
	else
		---@cast err string
		return false, err
	end
end

---With the deserialized header from a WGF file and the remaining string buffer, returns the sprite frame(s)
---@param headerTable table
---@param strbuf string.buffer
---@return love.Image[]?
---@return string? err
function deserializeSpriteFromWGF(headerTable, strbuf)
	---@type integer, integer
	local width, height = headerTable.width, headerTable.height

	-- Decode the data table
	local spriteInfo = strbuf:decode()
	---@cast spriteInfo table

	---@type love.ImageFormat
	local format = spriteInfo.format
	local sprite = {
		---@type love.ImageData[]
		cels = {},
		---@type {duration: number}[]
		frames = {},
		---@type {celIndices: integer[]}[]
		layers = {},
	}

	-- Create the cels
	for i, cel in ipairs(spriteInfo.cels) do
		---@type integer # Data size, in bytes
		local length = cel.size
		---@type integer, integer, integer, integer
		local x, y, w, h = cel.x, cel.y, cel.width, cel.height

		local data = love.image.newImageData(w, h, format)
		local dataPointer = ffi.cast("uint8_t*", data:getFFIPointer())

		-- Read the data into the temporary ImageData object
		local readSize = 0
		repeat
			local pointer, size = strbuf:ref()
			if size < 1 then
				print(("Buffer ended early (read total %d of required %d)"):format(readSize, length))
				return nil, "Buffer ended before expected"
			end
			local remainingBytes = length - readSize
			local lenToRead = math.min(remainingBytes, size)

			for j = 0, lenToRead - 1 do
				dataPointer[readSize + j] = pointer[j]
			end

			readSize = readSize + lenToRead
			strbuf:skip(lenToRead)
		until readSize == length

		-- Paste the data into the cel ImageData
		local createdCel = love.image.newImageData(width, height)

		createdCel:paste(data, x, y, 0, 0, w, h)
		sprite.cels[i] = createdCel

		-- Release the temporary ImageData
		data:release()
	end

	-- Create the frames
	for i, frameInfo in ipairs(spriteInfo.frames) do
		sprite.frames[i] = {
			duration = frameInfo.duration
		}
	end

	-- Create the layers
	for i, layerInfo in ipairs(spriteInfo.layers) do
		sprite.layers[i] = {
			celIndices = layerInfo.celIndices
		}
	end

	-- Create the final images
	local images = {}

	for i = 1, #sprite.frames do
		-- Make the ImageData for this frame
		local frameData = love.image.newImageData(width, height)

		-- For each layer in this frame, paste the contained data
		local cels = sprite.cels
		for layerIndex = #sprite.layers, 1, -1 do
			local layer = sprite.layers[layerIndex]
			local celIndex = layer.celIndices[i]
			if celIndex ~= 0 then
				local cel = cels[celIndex]
				alphaBlend(frameData, cel, 0, 0, 0, 0, width, height)
			end
		end

		images[i] = love.graphics.newImage(frameData)
	end

	return images
end

---@param path string
---@return TextureSource
function WgfLoader:handler(path)
	local parentPath = path
	if path:find("@") then
		parentPath = path:match("(.*)@")
	end

	---@type string # The require path (ex. "assets.resource")
	local requirePath = ""

	do
		-- Informalize
		-- Turns "assets/resource.wgf" into "assets.resource"
		requirePath = parentPath:match("(.*)%.wgf"):gsub("/", ".")
	end

	local cacheOptions = self.CACHE_OPTIONS
	local cacheCheckMode = cacheOptions.checkMode
	local cacheInfo = nil
	local usingCache = false

	---@type TextureSource
	local tSource

	if cacheCheckMode ~= "alwaysGenerate" then
		-- Check if we even need to create a new atlas, or if we can load
		-- "alwaysGenerate" means no caching at all
		cacheInfo = self:getCacheInfo(requirePath)
		---@cast cacheInfo WgfLoader.CacheInfo?
		if cacheCheckMode == "loadCacheWithoutCheck" then
			-- Ignore the check and load the cached atlas, if the files exist
			if
				cacheInfo and
				WGF_LOADER_VERSION == cacheInfo.WGF_LOADER_VERSION and
				self:doCacheFilesExist(cacheInfo)
			then
				-- Check passed
				usingCache = true
			end
		else -- "onChange"
			-- Check if the cache needs to be updated
			if cacheInfo then
				if
					WGF_LOADER_VERSION == cacheInfo.WGF_LOADER_VERSION and
					self:areSourceFilesChanged({parentPath}, cacheInfo)
				then
					-- Load the atlas
					usingCache = true
				else
					usingCache = false
				end
			else
				usingCache = false
			end
		end
	end

	if not usingCache then
		local file = assert(love.filesystem.newFile(parentPath, "r"))
		local success, images = deserializeWGF(file)
		if not success then
			error(images)
		end

		if #images == 1 then
			-- Only 1 frame
			local image = images[1]
			local tw, th = image:getDimensions()
			local quad = love.graphics.newQuad(0, 0, tw, th, tw, th)

			---@type TextureSource
			tSource = {
				texture = image,
				quad = quad,
				from = WgfLoader,
				fromId = 0,
			}
		else
			-- Combine all frames into one texture
			local tw, th = images[1]:getDimensions()
			local actualW, actualH = tw * #images, th
			local tempCanvas = love.graphics.newCanvas(actualW, actualH)
			---@type TextureSource[]
			local frames = {}

			love.graphics.push("all")
			love.graphics.reset()
			love.graphics.setCanvas(tempCanvas)
			for i = 1, #images do
				local x, y = tw * (i - 1), 0
				frames[i] = {
					texture = false,
					from = WgfLoader,
					fromId = 0,
					quad = love.graphics.newQuad(x, y, tw, th, actualW, actualH)
				}
				love.graphics.draw(images[i], x, y)
			end
			love.graphics.pop()

			local imageData = tempCanvas:newImageData()
			local image = love.graphics.newImage(imageData)
			imageData:release()

			-- Set the texture
			for i = 1, #images do
				frames[i].texture = image
			end

			---@type SheetSource
			tSource = {
				frames = frames,
				texture = image,
				quad = love.graphics.newQuad(0, 0, actualW, actualH, actualW, actualH),
				from = WgfLoader,
				fromId = 0,
			}
		end
	else
		-- Using the cache
		---@cast cacheInfo WgfLoader.CacheInfo
		local image = love.graphics.newImage(cacheInfo.cacheFiles[1])
		local tw, th = cacheInfo.width, cacheInfo.height
		local actualW, actualH = image:getDimensions()
		---@type TextureSource[]
		local frames = {}

		local quadInfo = cacheInfo.quadInfo
		for i = 1, #quadInfo do
			local x, y, w, h = unpack(quadInfo[i])
			frames[i] = {
				texture = image,
				from = WgfLoader,
				fromId = 0,
				quad = love.graphics.newQuad(x, y, w, h, actualW, actualH)
			}
		end

		tSource = {
			frames = frames,
			texture = image,
			quad = love.graphics.newQuad(0, 0, tw, th, image),
			from = WgfLoader,
			fromId = 0,
		}
	end

	if not usingCache and cacheCheckMode ~= "alwaysGenerate" then
		-- Save cache info if it's relevant
		local texture = tSource.texture
		local modifiedTimes = {}
		local quadInfo = {}
		local cacheFiles = {}
		local width, height = texture:getDimensions()

		---@type WgfLoader.CacheInfo
		cacheInfo = {
			modifiedTimes = modifiedTimes,
			quadInfo = quadInfo,
			cacheFiles = cacheFiles,
			width = width,
			height = height,
			WGF_LOADER_VERSION = WGF_LOADER_VERSION,
		}

		-- Store the last modified time
		local fileInfo = love.filesystem.getInfo(parentPath, "file")
		modifiedTimes[parentPath] = fileInfo.modtime

		-- Insert relevant info
		local frames = tSource.frames
		if frames then
			for i = 1, #frames do
				local frame = frames[i]
				-- Store the quad coordinates
				quadInfo[i] = {frame.quad:getViewport()}
			end
		else
			quadInfo[1] = {tSource.quad:getViewport()}
		end

		-- Render the texture
		local canvas = love.graphics.newCanvas(texture:getDimensions())
		love.graphics.push("all")
		love.graphics.setCanvas(canvas)
		love.graphics.origin()
		love.graphics.setColor(1, 1, 1)
		love.graphics.setBlendMode("alpha", "alphamultiply")
		love.graphics.draw(texture)
		love.graphics.pop()

		-- Save the texture
		local imgData = canvas:newImageData()
		canvas:release()
		self:ensureCacheDir()
		local texturePath = self:getCachePath(requirePath, "_tex.png")
		imgData:encode("png", texturePath)
		imgData:release()

		cacheFiles[#cacheFiles+1] = texturePath

		self:setCacheInfo(requirePath, cacheInfo)
	elseif cacheCheckMode == "alwaysGenerate" then
		-- Remove cache info
		self:setCacheInfo(requirePath, nil)
	end

	return tSource
end

---@param asset SheetSource | TextureSource
---@param path string
---@return AssetID id
function WgfLoader:register(asset, path)
	-- Handler should not register assets into the TextureLoader
	local id = WgfLoader.super.register(self, asset, path)
	if asset.frames then
		---@cast asset SheetSource
		local filepath = path
		if path:find("@") then
			filepath = path:match("(.*)@")
		end

		asset.fromId = SheetLoader:register(asset, filepath)
	else
		---@cast asset TextureSource
		asset.fromId = TextureLoader:register(asset, path)
	end
	return id
end

Loader.addCollection(WgfLoader)
TextureLoader:addExtension("WgfLoader", "wgf")
return WgfLoader
